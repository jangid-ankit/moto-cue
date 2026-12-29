import Foundation
import llama

enum LlamaBackendError: LocalizedError {
  case missingModelPath
  case modelLoadFailed(String)
  case contextInitFailed
  case tokenizeFailed
  case decodeFailed(Int32)
  case notLoaded

  var errorDescription: String? {
    switch self {
    case .missingModelPath: return "GGUF model file not found."
    case .modelLoadFailed(let path): return "Failed to load GGUF at \(path)"
    case .contextInitFailed: return "llama_init_from_model failed."
    case .tokenizeFailed: return "Tokenization failed."
    case .decodeFailed(let code): return "llama_process failed (\(code))."
    case .notLoaded: return "Model is not loaded."
    }
  }
}

/// Runs LFM3-1.7B GGUF on Metal GPU or CPU via `llama.cpp` b13721 with persistent
/// hybrid KV + short-conv prefix snapshot reuse and ephemeral turn context injection.
final class LlamaLFM3Backend: LLMGenerating, @unchecked Sendable {
  let kind: LLMBackendKind

  private let queue = DispatchQueue(label: "com.ankit.neurotorq.llm.llama", qos: .userInitiated)
  private let cancelLock = NSLock()
  private var _isCancelled = false
  private var _cancelGeneration: UInt64 = 0

  private static let initBackendOnce: Void = {
    // Skip ggml-metal's periodic MTLResidencySet keep-alive timer (`___ggml_metal_rsets_init_block_invoke`),
    // which otherwise polls continuously (~1.1–2.3% CPU on A18) even when running CPU-only or locked.
    setenv("GGML_METAL_NO_RESIDENCY", "1", 1)
    llama_backend_init()
  }()

  private var model: OpaquePointer?
  private var lctx: OpaquePointer?
  private var vocab: OpaquePointer?
  private var cachedSystemPrompt: String?
  private var cachedPrefixTokens: Int32 = 0
  private var cachedStateBytes: [UInt8]?
  private var tokImEnd: llama_token = LLAMA_TOKEN_NULL
  private let nCtx: Int32 = 2048
  private let nBatch: Int32 = 512

  init(kind: LLMBackendKind) {
    self.kind = kind
  }

  private var isCancelled: Bool {
    get {
      cancelLock.lock()
      defer { cancelLock.unlock() }
      return _isCancelled
    }
    set {
      cancelLock.lock()
      _isCancelled = newValue
      cancelLock.unlock()
    }
  }

  private func captureCancelGeneration() -> UInt64 {
    cancelLock.lock()
    defer { cancelLock.unlock() }
    return _cancelGeneration
  }

  private func isCancelled(for generation: UInt64) -> Bool {
    cancelLock.lock()
    defer { cancelLock.unlock() }
    return _isCancelled || _cancelGeneration != generation
  }

  func requestCancel() {
    cancelLock.lock()
    _isCancelled = true
    _cancelGeneration &+= 1
    cancelLock.unlock()
  }

  func load(modelPath: String?, config: LLMConfig) async throws -> (loadMs: Double, memDeltaMB: Double, totalMemMB: Double) {
    guard let modelPath else { throw LlamaBackendError.missingModelPath }
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do {
          self.unloadLocked()
          _ = Self.initBackendOnce

          let memBefore = MemorySampler.currentFootprintMB()
          let t0 = Date()

          var mparams = llama_model_default_params()
          mparams.n_gpu_layers = config.nGpuLayers

          guard let loaded = llama_model_load_from_file(modelPath, mparams) else {
            throw LlamaBackendError.modelLoadFailed(modelPath)
          }
          self.model = loaded
          guard let vocab = llama_model_get_vocab(loaded) else {
            self.unloadLocked()
            throw LlamaBackendError.contextInitFailed
          }
          self.vocab = vocab
          self.tokImEnd = Self.findToken(vocab: vocab, piece: "<|im_end|>")

          let cpuThreads = max(1, min(8, config.cpuThreads))
          var cparams = llama_context_default_params()
          cparams.n_ctx = UInt32(self.nCtx)
          cparams.n_batch = UInt32(self.nBatch)
          cparams.n_ubatch = UInt32(self.nBatch)
          cparams.n_threads = cpuThreads
          cparams.n_threads_batch = cpuThreads
          cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
          if config.nGpuLayers == 0 {
            // Prevent llama.cpp from offloading KQV attention or host tensor ops to Metal GPU
            // while iOS forbids GPU command buffers in background / locked CPU-only mode.
            cparams.offload_kqv = false
            cparams.op_offload = false
          }

          guard let ctx = llama_init_from_model(loaded, cparams) else {
            self.unloadLocked()
            throw LlamaBackendError.contextInitFailed
          }
          self.lctx = ctx
          self.cachedSystemPrompt = nil
          self.cachedPrefixTokens = 0

          let loadMs = Date().timeIntervalSince(t0) * 1000.0
          let memAfter = MemorySampler.currentFootprintMB()
          continuation.resume(returning: (loadMs, max(0, memAfter - memBefore), memAfter))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  func prewarm(systemPrompt: String) async throws -> (prefillTokens: Int, prefillMs: Double) {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do {
          let result = try self.ensurePrefixLocked(systemPrompt: systemPrompt, force: true)
          continuation.resume(returning: (result.tokens, result.ms))
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  func generate(
    query: String,
    turnContext: String?,
    history: [ConversationTurn],
    config: LLMConfig,
    onDelta: @escaping @Sendable (String) -> Void
  ) async throws -> LLMTurnMetrics {
    let callGen = captureCancelGeneration()
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do {
          let metrics = try self.runGenerationLocked(
            query: query,
            turnContext: turnContext,
            history: history,
            config: config,
            cancelGeneration: callGen,
            onDelta: onDelta)
          continuation.resume(returning: metrics)
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  func resetPrefix() async {
    await withCheckedContinuation { continuation in
      queue.async {
        if let lctx = self.lctx {
          llama_memory_clear(llama_get_memory(lctx), true)
        }
        self.cachedSystemPrompt = nil
        self.cachedPrefixTokens = 0
        self.cachedStateBytes = nil
        continuation.resume()
      }
    }
  }

  func unload() async {
    await withCheckedContinuation { continuation in
      queue.async {
        self.unloadLocked()
        continuation.resume()
      }
    }
  }

  // MARK: - Private (serial queue only)

  private func unloadLocked() {
    isCancelled = true
    if let lctx {
      llama_synchronize(lctx)
      llama_free(lctx)
      self.lctx = nil
    }
    if let model {
      llama_model_free(model)
      self.model = nil
    }
    vocab = nil
    tokImEnd = LLAMA_TOKEN_NULL
    cachedSystemPrompt = nil
    cachedPrefixTokens = 0
    cachedStateBytes = nil
  }

  private func ensurePrefixLocked(systemPrompt: String, force: Bool) throws -> (tokens: Int, ms: Double, wasWarm: Bool) {
    guard let lctx, let vocab else { throw LlamaBackendError.notLoaded }

    if !force && cachedSystemPrompt == systemPrompt && cachedPrefixTokens > 0 {
      if let snapshot = cachedStateBytes {
        let tRestore = Date()
        let loaded = snapshot.withUnsafeBufferPointer { buf in
          llama_state_seq_set_data(lctx, buf.baseAddress, buf.count, 0)
        }
        if loaded > 0 {
          let restoreMs = Date().timeIntervalSince(tRestore) * 1000.0
          return (0, restoreMs, true)
        }
      } else if llama_memory_seq_rm(llama_get_memory(lctx), 0, cachedPrefixTokens, -1) {
        return (0, 0, true)
      }
    }

    let t0 = Date()
    llama_memory_clear(llama_get_memory(lctx), true)
    let prefixText = "<|startoftext|><|im_start|>system\n\(systemPrompt)<|im_end|>\n"
    let toks = try tokenize(vocab: vocab, text: prefixText, addSpecial: false, parseSpecial: true)
    try decodeTokens(lctx: lctx, tokens: toks, startPos: 0, logitsLast: false)
    llama_synchronize(lctx)

    let stateSize = llama_state_seq_get_size(lctx, 0)
    if stateSize > 0 {
      var buf = [UInt8](repeating: 0, count: stateSize)
      let written = buf.withUnsafeMutableBufferPointer { dst in
        llama_state_seq_get_data(lctx, dst.baseAddress, stateSize, 0)
      }
      if written > 0 {
        if written < buf.count { buf.removeLast(buf.count - written) }
        cachedStateBytes = buf
      } else {
        cachedStateBytes = nil
      }
    } else {
      cachedStateBytes = nil
    }

    cachedSystemPrompt = systemPrompt
    cachedPrefixTokens = Int32(toks.count)
    let ms = Date().timeIntervalSince(t0) * 1000.0
    return (toks.count, ms, false)
  }

  private func runGenerationLocked(
    query: String,
    turnContext: String?,
    history: [ConversationTurn],
    config: LLMConfig,
    cancelGeneration: UInt64,
    onDelta: @Sendable (String) -> Void
  ) throws -> LLMTurnMetrics {
    guard let lctx, let vocab else { throw LlamaBackendError.notLoaded }
    cancelLock.lock()
    let cancelledBeforeStart = _cancelGeneration != cancelGeneration
    if !cancelledBeforeStart {
      _isCancelled = false
    }
    cancelLock.unlock()
    if cancelledBeforeStart {
      return LLMTurnMetrics(
        backend: kind,
        computeLabel: config.nGpuLayers == 0 ? "CPU (n_gpu=0, t=\(config.cpuThreads))" : "Metal GPU (ngl=\(config.nGpuLayers))",
        query: query,
        responseText: "",
        isWarmPrefix: false,
        sttLatencyMs: nil,
        prefillTokens: 0,
        prefillMs: 0,
        ttftMs: 0,
        firstSentenceMs: nil,
        totalMs: 0,
        outputTokens: 0,
        peakMemoryMB: MemorySampler.currentFootprintMB(),
        thermalStateLabel: ThermalHelper.label(),
        timestamp: Date()
      )
    }
    let turnStart = Date()

    let prefixInfo: (tokens: Int, ms: Double, wasWarm: Bool)
    if config.usePrefixCache {
      prefixInfo = try ensurePrefixLocked(systemPrompt: config.systemPrompt, force: false)
    } else {
      llama_memory_clear(llama_get_memory(lctx), true)
      cachedSystemPrompt = nil
      cachedPrefixTokens = 0
      cachedStateBytes = nil
      prefixInfo = (0, 0, false)
    }

    let effectiveUserTurn: String
    if let turnContext, !turnContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      effectiveUserTurn = "\(turnContext)\n\nRider question: \(query)"
    } else {
      effectiveUserTurn = query
    }

    // LFM3-1.7B defaults to reasoning (`<think>`) unless we close the think block in the opener.
    let historyPrefix = ConversationHistoryBuffer.chatMLPrefix(for: history)
    let assistantOpener = "<|im_start|>assistant\n<think></think>"
    let userPrompt: String
    let startPos: Int32
    if config.usePrefixCache {
      userPrompt = "\(historyPrefix)<|im_start|>user\n\(effectiveUserTurn)<|im_end|>\n\(assistantOpener)"
      startPos = cachedPrefixTokens
    } else {
      userPrompt = "<|startoftext|><|im_start|>system\n\(config.systemPrompt)<|im_end|>\n\(historyPrefix)<|im_start|>user\n\(effectiveUserTurn)<|im_end|>\n\(assistantOpener)"
      startPos = 0
    }

    let userToks = try tokenize(vocab: vocab, text: userPrompt, addSpecial: false, parseSpecial: true)
    let prefillStart = Date()
    do {
      try decodeTokens(lctx: lctx, tokens: userToks, startPos: startPos, logitsLast: true)
    } catch {
      // Clear cached hybrid/KV prefix state on decode failure so a single bad state cannot poison subsequent turns.
      llama_memory_clear(llama_get_memory(lctx), true)
      cachedSystemPrompt = nil
      cachedPrefixTokens = 0
      cachedStateBytes = nil
      if prefixInfo.wasWarm && !isCancelled(for: cancelGeneration) && config.usePrefixCache {
        _ = try ensurePrefixLocked(systemPrompt: config.systemPrompt, force: true)
        try decodeTokens(lctx: lctx, tokens: userToks, startPos: cachedPrefixTokens, logitsLast: true)
      } else {
        throw error
      }
    }
    llama_synchronize(lctx)
    let prefillMs = prefixInfo.ms + Date().timeIntervalSince(prefillStart) * 1000.0
    let totalPrefillTokens = prefixInfo.tokens + userToks.count

    let chainParams = llama_sampler_chain_default_params()
    guard let sampler = llama_sampler_chain_init(chainParams) else {
      throw LlamaBackendError.contextInitFailed
    }
    defer { llama_sampler_free(sampler) }

    if config.temperature <= 0.01 {
      llama_sampler_chain_add(sampler, llama_sampler_init_greedy())
    } else {
      llama_sampler_chain_add(sampler, llama_sampler_init_top_k(config.topK))
      llama_sampler_chain_add(sampler, llama_sampler_init_temp(config.temperature))
      llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32.random(in: 0..<UInt32.max)))
    }

    var thinkFilter = ThinkStreamFilter()
    var outputTokens = 0
    var pos = startPos + Int32(userToks.count)
    var ttftMs: Double?
    var firstSentenceMs: Double?
    var peakMemMB = MemorySampler.currentFootprintMB()

    for step in 0..<config.maxTokens {
      if isCancelled(for: cancelGeneration) { break }
      let token = llama_sampler_sample(sampler, lctx, -1)
      llama_sampler_accept(sampler, token)

      if llama_vocab_is_eog(vocab, token) || (tokImEnd != LLAMA_TOKEN_NULL && token == tokImEnd) {
        break
      }

      let piece = tokenToString(vocab: vocab, token: token)
      if !piece.isEmpty {
        let stepResult = thinkFilter.push(piece)
        if !stepResult.delta.isEmpty {
          let elapsed = Date().timeIntervalSince(turnStart) * 1000.0
          if ttftMs == nil { ttftMs = elapsed }
          if firstSentenceMs == nil && SentenceBoundary.isReadyToSpeak(thinkFilter.visibleText) {
            firstSentenceMs = elapsed
          }
          onDelta(stepResult.delta)
        }
        if stepResult.shouldStop {
          break
        }
      }
      outputTokens += 1

      if pos + 1 >= nCtx { break }
      try decodeTokens(lctx: lctx, tokens: [token], startPos: pos, logitsLast: true)
      pos += 1

      if step % 16 == 0 {
        peakMemMB = max(peakMemMB, MemorySampler.currentFootprintMB())
      }
    }

    let trailing = thinkFilter.finish()
    if !trailing.isEmpty {
      if ttftMs == nil { ttftMs = Date().timeIntervalSince(turnStart) * 1000.0 }
      onDelta(trailing)
    }
    let responseText = thinkFilter.visibleText

    let totalMs = Date().timeIntervalSince(turnStart) * 1000.0
    peakMemMB = max(peakMemMB, MemorySampler.currentFootprintMB())

    let computeLabel = config.nGpuLayers == 0
      ? "CPU (n_gpu=0, t=\(config.cpuThreads))"
      : "Metal GPU (ngl=\(config.nGpuLayers))"
    let metrics = LLMTurnMetrics(
      backend: kind,
      computeLabel: computeLabel,
      query: query,
      responseText: responseText.trimmingCharacters(in: .whitespacesAndNewlines),
      isWarmPrefix: prefixInfo.wasWarm,
      sttLatencyMs: nil,
      prefillTokens: totalPrefillTokens,
      prefillMs: prefillMs,
      ttftMs: ttftMs ?? totalMs,
      firstSentenceMs: firstSentenceMs,
      totalMs: totalMs,
      outputTokens: outputTokens,
      peakMemoryMB: peakMemMB,
      thermalStateLabel: ThermalHelper.label(),
      timestamp: Date()
    )
    print(String(
      format: "LLM_BENCH backend=%@ warm=%d prefill_tok=%d prefill_ms=%.0f ttft_ms=%.0f first_sent_ms=%.0f total_ms=%.0f out_tok=%d tok_s=%.1f mem_peak_mb=%.1f thermal=%@",
      kind.shortName, prefixInfo.wasWarm ? 1 : 0, totalPrefillTokens, prefillMs,
      metrics.ttftMs, firstSentenceMs ?? -1, totalMs, outputTokens,
      metrics.decodeTokPerSec, peakMemMB, metrics.thermalStateLabel
    ))
    return metrics
  }

  private func tokenize(vocab: OpaquePointer, text: String, addSpecial: Bool, parseSpecial: Bool) throws -> [llama_token] {
    let utf8Count = Int32(text.utf8.count)
    var tokens = [llama_token](repeating: 0, count: Int(utf8Count) + 16)
    let n = text.withCString { cStr in
      llama_tokenize(vocab, cStr, utf8Count, &tokens, Int32(tokens.count), addSpecial, parseSpecial)
    }
    if n < 0 {
      tokens = [llama_token](repeating: 0, count: Int(-n) + 4)
      let retry = text.withCString { cStr in
        llama_tokenize(vocab, cStr, utf8Count, &tokens, Int32(tokens.count), addSpecial, parseSpecial)
      }
      guard retry >= 0 else { throw LlamaBackendError.tokenizeFailed }
      return Array(tokens.prefix(Int(retry)))
    }
    return Array(tokens.prefix(Int(n)))
  }

  private func decodeTokens(lctx: OpaquePointer, tokens: [llama_token], startPos: Int32, logitsLast: Bool) throws {
    guard !tokens.isEmpty else { return }
    guard let batch = llama_batch_ext_init(lctx) else {
      throw LlamaBackendError.decodeFailed(-99)
    }
    defer { llama_batch_ext_free(batch) }

    var offset = 0
    while offset < tokens.count {
      let chunkCount = min(Int(nBatch), tokens.count - offset)
      llama_batch_ext_clear(batch)
      for i in 0..<chunkCount {
        let idx = llama_batch_ext_add_token(batch, 0, tokens[offset + i])
        guard idx >= 0 else { throw LlamaBackendError.decodeFailed(idx) }
        var pos: llama_pos = startPos + Int32(offset + i)
        llama_batch_ext_set_pos(batch, idx, &pos)
      }
      if logitsLast && offset + chunkCount == tokens.count {
        llama_batch_ext_set_output_logits(batch, Int32(chunkCount - 1), true)
      }
      let rc = llama_process(lctx, LLAMA_PROCESS_TYPE_DECODE, batch)
      guard rc == 0 else { throw LlamaBackendError.decodeFailed(rc) }
      offset += chunkCount
    }
  }

  private func tokenToString(vocab: OpaquePointer, token: llama_token) -> String {
    var buf = [CChar](repeating: 0, count: 64)
    var n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
    if n < 0 {
      buf = [CChar](repeating: 0, count: Int(-n) + 1)
      n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
    }
    guard n > 0 else { return "" }
    let bytes = buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func findToken(vocab: OpaquePointer, piece: String) -> llama_token {
    let count = llama_vocab_n_tokens(vocab)
    for t in 0..<count {
      if let text = llama_vocab_get_text(vocab, t), String(cString: text) == piece {
        return t
      }
    }
    return LLAMA_TOKEN_NULL
  }
}
