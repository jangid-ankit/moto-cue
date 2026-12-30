import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

enum FoundationModelsBackendError: LocalizedError {
  case unsupportedOS
  case unavailable(String)

  var errorDescription: String? {
    switch self {
    case .unsupportedOS:
      return "Apple FoundationModels requires iOS 26 or newer."
    case .unavailable(let reason):
      return "Apple FoundationModels unavailable: \(reason)"
    }
  }
}

/// Runs Apple's built-in on-device ~3B system model (ANE/GPU) as a zero-download baseline.
final class FoundationModelsBackend: LLMGenerating, @unchecked Sendable {
  let kind: LLMBackendKind = .appleFoundationModels

  private let lock = NSLock()
  private var _isCancelled = false
  private var _isLoaded = false
  private var _loadGeneration: UInt64 = 0
  private var _warmedSystemPrompt: String?
  private var _storedSession: Any?

  private var isCancelled: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return _isCancelled
    }
    set {
      lock.lock()
      _isCancelled = newValue
      lock.unlock()
    }
  }

  func requestCancel() {
    isCancelled = true
  }

  func load(modelPath: String?, config: LLMConfig) async throws -> (loadMs: Double, memDeltaMB: Double, totalMemMB: Double) {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      isCancelled = false
      let memBefore = MemorySampler.currentFootprintMB()
      let t0 = Date()
      let model = SystemLanguageModel.default
      guard model.isAvailable else {
        throw FoundationModelsBackendError.unavailable(String(describing: model.availability))
      }
      let session = LanguageModelSession(model: model, instructions: config.systemPrompt)
      if config.usePrefixCache {
        session.prewarm()
      }
      lock.withLock {
        _storedSession = session
        _isLoaded = true
        _loadGeneration &+= 1
        _warmedSystemPrompt = config.usePrefixCache ? config.systemPrompt : nil
      }

      let loadMs = Date().timeIntervalSince(t0) * 1000.0
      let memAfter = MemorySampler.currentFootprintMB()
      return (loadMs, max(0, memAfter - memBefore), memAfter)
    }
    #endif
    throw FoundationModelsBackendError.unsupportedOS
  }

  func prewarm(systemPrompt: String) async throws -> (prefillTokens: Int, prefillMs: Double) {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      let t0 = Date()
      let session = LanguageModelSession(model: .default, instructions: systemPrompt)
      session.prewarm()
      lock.withLock {
        _storedSession = session
        _warmedSystemPrompt = systemPrompt
      }
      let ms = Date().timeIntervalSince(t0) * 1000.0
      return (0, ms)
    }
    #endif
    throw FoundationModelsBackendError.unsupportedOS
  }

  func generate(
    query: String,
    turnContext: String?,
    history: [ConversationTurn],
    config: LLMConfig,
    onDelta: @escaping @Sendable (String) -> Void
  ) async throws -> LLMTurnMetrics {
    #if canImport(FoundationModels)
    if #available(iOS 26.0, *) {
      isCancelled = false
      let gen = lock.withLock { _loadGeneration }
      let turnStart = Date()

      let session: LanguageModelSession
      let wasWarm: Bool
      if config.usePrefixCache,
         let cached = takeSessionIfMatches(config.systemPrompt)
      {
        session = cached
        wasWarm = true
      } else {
        session = LanguageModelSession(model: .default, instructions: config.systemPrompt)
        wasWarm = false
      }

      let historyPrefix = ConversationHistoryBuffer.plainTextPrefix(for: history)
      let effectivePrompt: String
      if let turnContext, !turnContext.isEmpty {
        effectivePrompt = "\(historyPrefix)\(turnContext)\n\nRider question: \(query)"
      } else {
        effectivePrompt = "\(historyPrefix)\(query)"
      }

      let options = GenerationOptions(
        temperature: Double(config.temperature),
        maximumResponseTokens: config.maxTokens
      )

      var lastContent = ""
      var ttftMs: Double?
      var firstSentenceMs: Double?
      var peakMemMB = MemorySampler.currentFootprintMB()

      let stream = session.streamResponse(to: effectivePrompt, options: options)
      for try await snapshot in stream {
        if isCancelled { break }
        let full = snapshot.content
        if full.count > lastContent.count {
          let delta = String(full.dropFirst(lastContent.count))
          let elapsed = Date().timeIntervalSince(turnStart) * 1000.0
          if ttftMs == nil {
            ttftMs = elapsed
          }
          lastContent = full
          if firstSentenceMs == nil && SentenceBoundary.isReadyToSpeak(lastContent) {
            firstSentenceMs = elapsed
          }
          onDelta(delta)
        }
        peakMemMB = max(peakMemMB, MemorySampler.currentFootprintMB())
      }

      if config.usePrefixCache && !isCancelled {
        let stillValid = lock.withLock { _isLoaded && _loadGeneration == gen }
        if stillValid {
          let next = LanguageModelSession(model: .default, instructions: config.systemPrompt)
          next.prewarm()
          lock.withLock {
            if _isLoaded && _loadGeneration == gen {
              _storedSession = next
              _warmedSystemPrompt = config.systemPrompt
            }
          }
        }
      }

      let totalMs = Date().timeIntervalSince(turnStart) * 1000.0
      let approxWords = lastContent.split(whereSeparator: \.isWhitespace).count
      let approxTokens = max(approxWords, Int((Double(approxWords) * 1.33).rounded()))

      return LLMTurnMetrics(
        backend: kind,
        computeLabel: kind.computeTag,
        query: query,
        responseText: lastContent.trimmingCharacters(in: .whitespacesAndNewlines),
        isWarmPrefix: wasWarm,
        sttLatencyMs: nil,
        prefillTokens: 0,
        prefillMs: 0,
        ttftMs: ttftMs ?? totalMs,
        firstSentenceMs: firstSentenceMs,
        totalMs: totalMs,
        outputTokens: approxTokens,
        peakMemoryMB: peakMemMB,
        thermalStateLabel: ThermalHelper.label(),
        timestamp: Date()
      )
    }
    #endif
    throw FoundationModelsBackendError.unsupportedOS
  }

  func resetPrefix() async {
    lock.withLock {
      _storedSession = nil
      _warmedSystemPrompt = nil
    }
  }

  func unload() async {
    lock.withLock {
      _isCancelled = true
      _isLoaded = false
      _loadGeneration &+= 1
      _storedSession = nil
      _warmedSystemPrompt = nil
    }
  }

  #if canImport(FoundationModels)
  @available(iOS 26.0, *)
  private func takeSessionIfMatches(_ prompt: String) -> LanguageModelSession? {
    lock.lock()
    defer { lock.unlock() }
    guard _warmedSystemPrompt == prompt, let session = _storedSession as? LanguageModelSession else {
      return nil
    }
    _storedSession = nil
    _warmedSystemPrompt = nil
    return session
  }
  #endif
}
