import Foundation
import UIKit

struct PipelineTurnRecord: Identifiable, Sendable {
  let id = UUID()
  let query: String
  let responseText: String
  let sttLatencyMs: Double
  let llmTTFTMs: Double
  let llmFirstSentenceMs: Double?
  let llmTotalMs: Double
  let ttsTTFAMs: Double?
  let ttsAudioSec: Double?
  let tokPerSec: Double
  let combinedMemoryMB: Double
  let thermalState: String
  let computeTag: String
  let usedFastPath: Bool

  var totalToFirstTokenMs: Double { sttLatencyMs + llmTTFTMs }
  var totalToFirstSentenceMs: Double { sttLatencyMs + (llmFirstSentenceMs ?? llmTTFTMs) }
  var totalToFirstAudioMs: Double? { ttsTTFAMs }
}

@MainActor
final class LLMSession: ObservableObject {
  @Published var selectedBackend: LLMBackendKind = .llamaLFM3Q4_0 {
    didSet { UserDefaults.standard.set(selectedBackend.rawValue, forKey: Self.keySelectedBackend) }
  }
  @Published var systemPrompt: String = LLMConfig.defaultSystemPrompt {
    didSet { UserDefaults.standard.set(systemPrompt, forKey: Self.keySystemPrompt) }
  }
  @Published var usePrefixCache: Bool = true {
    didSet { UserDefaults.standard.set(usePrefixCache, forKey: Self.keyUsePrefixCache) }
  }
  @Published var temperature: Float = 0.1
  @Published var maxTokens: Int = 64 {
    didSet { UserDefaults.standard.set(maxTokens, forKey: Self.keyMaxTokens) }
  }
  /// User's saved foreground GPU layer preference (`99` = Metal GPU, `0` = Zero-GPU CPU).
  @Published var nGpuLayers: Int32 = 99 {
    didSet { UserDefaults.standard.set(Int(nGpuLayers), forKey: Self.keyNGpuLayers) }
  }
  @Published var cpuThreads: Int32 = 4 {
    didSet { UserDefaults.standard.set(Int(cpuThreads), forKey: Self.keyCpuThreads) }
  }
  @Published var customPrompt: String = ""

  private static let keySelectedBackend = "lab.llm.selectedBackend"
  private static let keySystemPrompt = "lab.llm.systemPrompt"
  private static let keyUsePrefixCache = "lab.llm.usePrefixCache"
  private static let keyMaxTokens = "lab.llm.maxTokens"
  private static let keyNGpuLayers = "lab.llm.nGpuLayers"
  private static let keyCpuThreads = "lab.llm.cpuThreads"

  init() {
    let d = UserDefaults.standard
    if let raw = d.string(forKey: Self.keySelectedBackend), let backend = LLMBackendKind(rawValue: raw) {
      selectedBackend = backend
    }
    if let savedPrompt = d.string(forKey: Self.keySystemPrompt) {
      systemPrompt = savedPrompt
    }
    if d.object(forKey: Self.keyUsePrefixCache) != nil {
      usePrefixCache = d.bool(forKey: Self.keyUsePrefixCache)
    }
    if d.object(forKey: Self.keyMaxTokens) != nil {
      let maxT = d.integer(forKey: Self.keyMaxTokens)
      if maxT >= 24 && maxT <= 256 { maxTokens = maxT }
    }
    if d.object(forKey: Self.keyNGpuLayers) != nil {
      nGpuLayers = Int32(d.integer(forKey: Self.keyNGpuLayers))
    }
    if d.object(forKey: Self.keyCpuThreads) != nil {
      let threads = Int32(d.integer(forKey: Self.keyCpuThreads))
      if threads >= 2 && threads <= 6 { cpuThreads = threads }
    }
  }

  @Published private(set) var loadedBackend: LLMBackendKind?
  @Published private(set) var activeRuntimeGpuLayers: Int32 = 99
  @Published private(set) var lastComputeSwitch: String = "—"
  @Published private(set) var computeSwitchLog: [String] = []
  @Published private(set) var isLoading: Bool = false
  @Published private(set) var isGenerating: Bool = false
  @Published private(set) var isSweeping: Bool = false
  @Published private(set) var isSwitchingCompute: Bool = false
  @Published var status: String = "Select a backend and Load."
  @Published private(set) var lastLoadMs: Double?
  @Published private(set) var lastPrewarmMs: Double?
  @Published private(set) var modelMemoryDeltaMB: Double?
  @Published private(set) var currentMemoryMB: Double = MemorySampler.currentFootprintMB()
  @Published private(set) var streamingText: String = ""

  @Published private(set) var results: [LLMTurnMetrics] = []
  @Published private(set) var pipelineTurns: [PipelineTurnRecord] = []

  let downloader = GGUFDownloader()
  private var backend: (any LLMGenerating)?
  private var pendingRuntimeSwitch: (layers: Int32, reason: String)?
  private var currentTurnAccumulatedText: String = ""
  private var isAppActive: Bool { UIApplication.shared.applicationState == .active }

  nonisolated static func normalizedComputeTag(from computeLabel: String, fallback: String) -> String {
    if computeLabel.hasPrefix("CPU") { return "CPU" }
    if computeLabel.hasPrefix("Metal") { return "Metal GPU" }
    return fallback
  }

  var currentConfig: LLMConfig {
    makeConfig(nGpuLayers: activeRuntimeGpuLayers)
  }

  private func makeConfig(nGpuLayers layers: Int32) -> LLMConfig {
    LLMConfig(
      systemPrompt: systemPrompt,
      maxTokens: maxTokens,
      temperature: temperature,
      topK: 50,
      nGpuLayers: layers,
      cpuThreads: cpuThreads,
      usePrefixCache: usePrefixCache
    )
  }

  var activeComputeTag: String {
    guard let loadedBackend else { return "load" }
    if !loadedBackend.requiresDownload { return loadedBackend.computeTag }
    return activeRuntimeGpuLayers == 0 ? "CPU" : "Metal GPU"
  }

  var lastMetrics: LLMTurnMetrics? { results.last }

  var isReady: Bool {
    loadedBackend != nil && backend != nil && !isLoading && !isSwitchingCompute
  }

  func loadSelectedBackend(runtimeGpuLayersOverride: Int32? = nil) async {
    guard !isLoading && !isGenerating && !isSwitchingCompute else { return }
    let kind = selectedBackend
    if kind.requiresDownload && !downloader.isPresent(kind) {
      status = "Download \(kind.shortName) first."
      return
    }

    let targetLayers = runtimeGpuLayersOverride ?? nGpuLayers
    await unloadCurrent()
    isLoading = true
    let loadComputeLabel = kind.requiresDownload ? (targetLayers == 0 ? "CPU" : "Metal GPU") : kind.computeTag
    status = "Loading \(kind.shortName) (\(loadComputeLabel))…"

    let instance: any LLMGenerating
    switch kind {
    case .llamaLFM3Q4_0, .llamaLFM3Q4_K_M:
      instance = LlamaLFM3Backend(kind: kind)
    case .appleFoundationModels:
      instance = FoundationModelsBackend()
    }

    do {
      let modelPath = downloader.fileURL(for: kind)?.path
      let loaded = try await instance.load(modelPath: modelPath, config: makeConfig(nGpuLayers: targetLayers))
      backend = instance
      loadedBackend = kind
      activeRuntimeGpuLayers = targetLayers
      lastLoadMs = loaded.loadMs
      modelMemoryDeltaMB = loaded.memDeltaMB
      currentMemoryMB = loaded.totalMemMB

      if usePrefixCache && kind != .appleFoundationModels {
        status = "Prewarming KV cache prefix…"
        let warm = try await instance.prewarm(systemPrompt: systemPrompt)
        lastPrewarmMs = warm.prefillMs
        status = String(
          format: "Ready: %@ %@ (load %.0f ms, prefix %d tok / %.0f ms, +%.0f MB)",
          kind.shortName, loadComputeLabel, loaded.loadMs, warm.prefillTokens, warm.prefillMs, loaded.memDeltaMB
        )
      } else {
        lastPrewarmMs = nil
        status = String(
          format: "Ready: %@ %@ (load %.0f ms, +%.0f MB)",
          kind.shortName, loadComputeLabel, loaded.loadMs, loaded.memDeltaMB
        )
      }
    } catch {
      loadedBackend = nil
      backend = nil
      status = "Load failed: \(error.localizedDescription)"
    }
    isLoading = false
    if let pending = pendingRuntimeSwitch {
      pendingRuntimeSwitch = nil
      await switchRuntimeGpuLayers(pending.layers, reason: pending.reason)
    }
  }

  /// Safely quiesces an active Metal/CPU model and reloads with `targetLayers` without modifying
  /// the user's saved `nGpuLayers` preference. Coalesces overlapping requests so lock-screen
  /// switches to CPU are never dropped while a load or previous switch is in flight.
  func switchRuntimeGpuLayers(_ targetLayers: Int32, reason: String) async {
    if isLoading || isSwitchingCompute {
      pendingRuntimeSwitch = (layers: targetLayers, reason: reason)
      return
    }
    guard let loadedBackend, loadedBackend.requiresDownload else {
      pendingRuntimeSwitch = nil
      return
    }
    guard activeRuntimeGpuLayers != targetLayers else {
      pendingRuntimeSwitch = nil
      return
    }

    isSwitchingCompute = true
    defer { isSwitchingCompute = false }

    var nextRequest: (layers: Int32, reason: String)? = (layers: targetLayers, reason: reason)
    while let request = nextRequest {
      nextRequest = nil
      guard let activeBackendKind = self.loadedBackend, activeBackendKind.requiresDownload else {
        pendingRuntimeSwitch = nil
        break
      }
      guard activeRuntimeGpuLayers != request.layers else {
        if let pending = pendingRuntimeSwitch {
          pendingRuntimeSwitch = nil
          nextRequest = pending
        }
        continue
      }
      guard let modelPath = downloader.fileURL(for: activeBackendKind)?.path else {
        pendingRuntimeSwitch = nil
        break
      }

      if isGenerating {
        backend?.requestCancel()
      }
      await backend?.unload()
      backend = nil

      let label = request.layers == 0 ? "CPU" : "Metal GPU"
      status = "Switching to \(label) (\(request.reason))…"

      let instance = LlamaLFM3Backend(kind: activeBackendKind)
      do {
        let loaded = try await instance.load(modelPath: modelPath, config: makeConfig(nGpuLayers: request.layers))
        backend = instance
        activeRuntimeGpuLayers = request.layers
        lastLoadMs = loaded.loadMs
        modelMemoryDeltaMB = loaded.memDeltaMB
        currentMemoryMB = loaded.totalMemMB

        if usePrefixCache {
          let warm = try await instance.prewarm(systemPrompt: systemPrompt)
          lastPrewarmMs = warm.prefillMs
        }
        recordComputeSwitch("\(label) · \(request.reason)")
        status = "\(label) ready (\(request.reason))"
      } catch {
        self.loadedBackend = nil
        self.backend = nil
        pendingRuntimeSwitch = nil
        recordComputeSwitch("Failed -> \(label) (\(request.reason))")
        status = "Compute switch failed: \(error.localizedDescription)"
        break
      }

      if let pending = pendingRuntimeSwitch {
        pendingRuntimeSwitch = nil
        nextRequest = pending
      }
    }
  }

  func recordComputeSwitch(_ summary: String) {
    lastComputeSwitch = summary
    let fmt = DateFormatter()
    fmt.dateFormat = "HH:mm:ss"
    let line = "\(fmt.string(from: Date()))  \(summary)"
    computeSwitchLog.insert(line, at: 0)
    if computeSwitchLog.count > 6 {
      computeSwitchLog.removeLast()
    }
    print("COMPUTE_SWITCH: \(line)")
  }

  func prewarmPrefix() async {
    guard let backend, !isGenerating && !isLoading else { return }
    isLoading = true
    status = "Prewarming system prompt KV cache…"
    do {
      let warm = try await backend.prewarm(systemPrompt: systemPrompt)
      lastPrewarmMs = warm.prefillMs
      status = String(format: "Prefix cached (%d tok in %.0f ms).", warm.prefillTokens, warm.prefillMs)
    } catch {
      status = "Prewarm failed: \(error.localizedDescription)"
    }
    isLoading = false
  }

  func unloadCurrent() async {
    if let backend {
      backend.requestCancel()
      await backend.unload()
    }
    backend = nil
    loadedBackend = nil
    streamingText = ""
    currentMemoryMB = MemorySampler.currentFootprintMB()
  }

  func cancelGeneration() {
    backend?.requestCancel()
    status = "Cancelled."
  }

  func sendCustomPrompt(telemetry: TelemetryStore? = nil, navigation: NavigationStore? = nil) async {
    let query = customPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    customPrompt = ""
    let turnCtx = telemetry.flatMap { store in
      BikePromptFormatter.buildEphemeralTurnContext(
        query: query,
        snap: store.liveSnapshot,
        ringBuffer: store.ringBuffer,
        recentRides: store.rides,
        navSnapshot: navigation?.snapshot)
    }
    _ = await runSingle(query: query, turnContext: turnCtx)
  }

  func runBikeQuerySweep(repeatCount: Int = 1) async {
    guard isReady && !isGenerating && !isSweeping else { return }
    isSweeping = true
    defer { isSweeping = false }

    let queries = LLMConfig.benchmarkQueries
    for round in 1...repeatCount {
      for q in queries {
        if Task.isCancelled { return }
        status = repeatCount > 1 ? "Round \(round)/\(repeatCount): \(q)" : "Running: \(q)"
        _ = await runSingle(query: q)
      }
    }
    status = "Sweep complete (\(repeatCount * queries.count) turn(s))."
  }

  /// Triggered by Moonshine `LineCompleted` in either Always-On Gated or ENT On-Demand mode.
  /// Runs deterministic telemetry routing first (<1 ms), then falls back to LFM3 with ephemeral
  /// live telemetry context so the KV prefix stays warm.
  func handlePipelineTranscript(
    _ text: String,
    sttLatencyMs: Double,
    tts: TTSSession? = nil,
    telemetry: TelemetryStore? = nil,
    navigation: NavigationStore? = nil,
    configureAudioSessionForTTS: Bool = true,
    onBeforeTTSSpeak: (() async -> Void)? = nil,
    muteMic: ((Bool) -> Void)? = nil
  ) async {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if DeterministicIntentRouter.isFillerOnlyUtterance(trimmed) {
      print("PIPELINE: ignored filler fragment: \(trimmed)")
      if isAppActive { status = "Ignored filler: \"\(trimmed)\"" }
      return
    }
    guard !isGenerating else {
      print("PIPELINE: skipped overlapping transcript while generating: \(trimmed)")
      return
    }

    let utilityAnswer = DeterministicIntentRouter.tryUtilityAnswer(query: trimmed)
    let navIntent = utilityAnswer == nil ? navigation.flatMap { nav in
      DeterministicIntentRouter.tryNavigationIntent(
        query: trimmed,
        navSnapshot: nav.snapshot,
        etaDate: nav.etaDate,
        lastSpokenCue: nav.lastSpokenCue?.text)
    } : nil
    let snap = telemetry?.liveSnapshot
    let rides = telemetry?.rides ?? []
    var poiDeterministic: DeterministicAnswer?
    var dynamicPOIContext: String?

    if utilityAnswer == nil && navIntent == nil,
       let navigation, navigation.isNavigating,
       let poiIntent = DeterministicIntentRouter.parsePOISearchIntent(trimmed)
    {
      let poiSet = await navigation.fetchAndClassifyPOIs(
        category: poiIntent.category,
        brandFilter: poiIntent.brandFilter
      )
      if let poiSet {
        if poiIntent.isAnalytical {
          dynamicPOIContext = RoutePOIClassifier.formatForPrompt(poiSet)
        } else {
          poiDeterministic = DeterministicAnswer(
            intent: "poi_\(poiIntent.category.label.lowercased())",
            text: RoutePOIClassifier.formatSpokenAnswer(poiSet, brandFilter: poiIntent.brandFilter)
          )
        }
      } else if navigation.poiError != nil, !poiIntent.isAnalytical {
        // Keep raw HTTP errors in navigation.poiError for the Nav tab; speak a brief fallback.
        poiDeterministic = DeterministicAnswer(
          intent: "poi_error",
          text: "Couldn't search along the route right now."
        )
      }
    }

    let deterministic = utilityAnswer ?? navIntent?.answer ?? poiDeterministic ?? snap.flatMap {
      DeterministicIntentRouter.tryDeterministicAnswer(
        query: trimmed,
        snap: $0,
        recentRides: rides,
        deferToPromptWhenDisconnected: true)
    }

    if deterministic == nil && !isReady {
      status = "LLM not ready for query: \(trimmed)"
      return
    }

    let turnClockStart = Date()
    let firstAudioLock = NSLock()
    var firstAudioElapsedMs: Double?
    let ttsAvailable = tts?.isReady == true

    var liveTTS: (any TTSLiveStream)?
    var didMuteMic = false
    defer {
      tts?.finishLiveSpeakingState()
      if didMuteMic {
        muteMic?(false)
      }
    }

    if ttsAvailable, let tts {
      muteMic?(true)
      didMuteMic = true
      await onBeforeTTSSpeak?()
      if isAppActive {
        status = "1/4 Opening \(tts.loadedBackend?.shortName ?? "TTS") stream…"
      }
      do {
        liveTTS = try await tts.openLiveStream(configureAudioSession: configureAudioSessionForTTS) {
          firstAudioLock.lock()
          if firstAudioElapsedMs == nil {
            firstAudioElapsedMs = sttLatencyMs + Date().timeIntervalSince(turnClockStart) * 1000.0
          }
          firstAudioLock.unlock()
        }
      } catch {
        status = "TTS open error: \(error.localizedDescription)"
        liveTTS = nil
      }
    }

    // Fast-path (<1 ms, 0 LLM CPU/GPU)
    if let deterministic {
      let fastStart = Date()
      if isAppActive { streamingText = deterministic.text }
      let initialRecord = PipelineTurnRecord(
        query: trimmed,
        responseText: deterministic.text,
        sttLatencyMs: sttLatencyMs,
        llmTTFTMs: 0,
        llmFirstSentenceMs: 0,
        llmTotalMs: Date().timeIntervalSince(fastStart) * 1000.0,
        ttsTTFAMs: nil,
        ttsAudioSec: nil,
        tokPerSec: 0,
        combinedMemoryMB: MemorySampler.currentFootprintMB(),
        thermalState: ThermalHelper.label(),
        computeTag: "Fast-Path (\(deterministic.intent))",
        usedFastPath: true
      )
      let recordID = initialRecord.id
      pipelineTurns.append(initialRecord)

      var ttsAudioSec: Double?
      if let liveTTS {
        liveTTS.enqueue(deterministic.text)
        let summary = await liveTTS.finish()
        ttsAudioSec = summary.totalAudioSec
        let drainTimeout = max(3.0, summary.totalAudioSec + 2.0)
        _ = await tts?.player.waitUntilDrained(timeoutSeconds: drainTimeout)
        if configureAudioSessionForTTS {
          try? await Task.sleep(nanoseconds: 250_000_000)
        }
      }

      if let navCommand = navIntent?.command, let navigation {
        Task { @MainActor in
          navigation.execute(navCommand)
        }
      }

      firstAudioLock.lock()
      let ttfa = firstAudioElapsedMs
      firstAudioLock.unlock()

      let updated = PipelineTurnRecord(
        query: trimmed,
        responseText: deterministic.text,
        sttLatencyMs: sttLatencyMs,
        llmTTFTMs: 0,
        llmFirstSentenceMs: 0,
        llmTotalMs: initialRecord.llmTotalMs,
        ttsTTFAMs: ttfa,
        ttsAudioSec: ttsAudioSec,
        tokPerSec: 0,
        combinedMemoryMB: MemorySampler.currentFootprintMB(),
        thermalState: ThermalHelper.label(),
        computeTag: "Fast-Path (\(deterministic.intent))",
        usedFastPath: true
      )
      if let idx = pipelineTurns.firstIndex(where: { $0.id == recordID }) {
        pipelineTurns[idx] = updated
      }
      if let ttfa {
        status = String(format: "Fast-Path 1st audio: %.0f ms (STT %.0f · %@)", ttfa, sttLatencyMs, deterministic.intent)
      } else {
        status = String(format: "Fast-Path: %.0f ms (%@)", sttLatencyMs, deterministic.intent)
      }
      return
    }

    // Standard LFM3 / FM path with ephemeral bike telemetry + compact nav JSON + optional POI context
    let turnContext = telemetry.flatMap { store in
      BikePromptFormatter.buildEphemeralTurnContext(
        query: trimmed,
        snap: store.liveSnapshot,
        ringBuffer: store.ringBuffer,
        recentRides: store.rides,
        navSnapshot: navigation?.snapshot,
        poiContext: dynamicPOIContext ?? navigation?.currentPOIPromptBlock())
    }

    let chunkerBox = PhraseChunkerBox()
    let activeTTS = liveTTS
    if isAppActive {
      status = "2/4 Generating reply…"
    }

    guard let metrics = await runSingle(
      query: trimmed,
      turnContext: turnContext,
      sttLatencyMs: sttLatencyMs,
      onFullTextUpdate: { full in
        guard let activeTTS else { return }
        if let phrase = chunkerBox.consume(fullText: full) {
          activeTTS.enqueue(phrase)
        }
      }
    ) else {
      await liveTTS?.cancel()
      return
    }

    let initialRecord = PipelineTurnRecord(
      query: trimmed,
      responseText: metrics.responseText,
      sttLatencyMs: sttLatencyMs,
      llmTTFTMs: metrics.ttftMs,
      llmFirstSentenceMs: metrics.firstSentenceMs,
      llmTotalMs: metrics.totalMs,
      ttsTTFAMs: nil,
      ttsAudioSec: nil,
      tokPerSec: metrics.decodeTokPerSec,
      combinedMemoryMB: MemorySampler.currentFootprintMB(),
      thermalState: metrics.thermalStateLabel,
      computeTag: Self.normalizedComputeTag(from: metrics.computeLabel, fallback: activeComputeTag),
      usedFastPath: false
    )
    let recordID = initialRecord.id
    pipelineTurns.append(initialRecord)

    var ttsAudioSec: Double?
    if let liveTTS {
      if let remainder = chunkerBox.flushRemainder(fullText: metrics.responseText) {
        liveTTS.enqueue(remainder)
      }
      if isAppActive { status = "3/4 Waiting for TTS synth…" }
      let summary = await liveTTS.finish()
      ttsAudioSec = summary.totalAudioSec
      let drainTimeout = max(3.0, summary.totalAudioSec + 2.0)
      if isAppActive {
        status = String(format: "4/4 Playing %.1fs audio…", summary.totalAudioSec)
      }
      _ = await tts?.player.waitUntilDrained(timeoutSeconds: drainTimeout)
      if configureAudioSessionForTTS {
        try? await Task.sleep(nanoseconds: 250_000_000)
      }
    }

    firstAudioLock.lock()
    let totalToFirstAudio = firstAudioElapsedMs
    firstAudioLock.unlock()

    let record = PipelineTurnRecord(
      query: trimmed,
      responseText: metrics.responseText,
      sttLatencyMs: sttLatencyMs,
      llmTTFTMs: metrics.ttftMs,
      llmFirstSentenceMs: metrics.firstSentenceMs,
      llmTotalMs: metrics.totalMs,
      ttsTTFAMs: totalToFirstAudio,
      ttsAudioSec: ttsAudioSec,
      tokPerSec: metrics.decodeTokPerSec,
      combinedMemoryMB: MemorySampler.currentFootprintMB(),
      thermalState: metrics.thermalStateLabel,
      computeTag: Self.normalizedComputeTag(from: metrics.computeLabel, fallback: activeComputeTag),
      usedFastPath: false
    )
    if let idx = pipelineTurns.firstIndex(where: { $0.id == recordID }) {
      pipelineTurns[idx] = record
    } else {
      pipelineTurns.append(record)
    }
    if let ttfa = totalToFirstAudio {
      status = String(
        format: "E2E 1st audio: %.0f ms (STT %.0f · LLM %.0f · %@)",
        ttfa, sttLatencyMs, metrics.firstSentenceMs ?? metrics.ttftMs,
        tts?.loadedBackend?.shortName ?? "TTS"
      )
    } else {
      status = String(
        format: "E2E 1st phrase: %.0f ms (STT %.0f + LLM %.0f)",
        record.totalToFirstSentenceMs, sttLatencyMs, metrics.firstSentenceMs ?? metrics.ttftMs
      )
    }
  }

  private func runSingle(
    query: String,
    turnContext: String? = nil,
    sttLatencyMs: Double? = nil,
    onFullTextUpdate: ((String) -> Void)? = nil
  ) async -> LLMTurnMetrics? {
    guard let backend, !isGenerating else { return nil }
    isGenerating = true
    currentTurnAccumulatedText = ""
    if isAppActive || !streamingText.isEmpty {
      streamingText = ""
    }
    defer {
      isGenerating = false
      currentTurnAccumulatedText = ""
      currentMemoryMB = MemorySampler.currentFootprintMB()
    }

    do {
      let raw = try await backend.generate(query: query, turnContext: turnContext, config: currentConfig) { [weak self] delta in
        Task { @MainActor in
          guard let self else { return }
          self.currentTurnAccumulatedText += delta
          let full = self.currentTurnAccumulatedText
          if self.isAppActive {
            self.streamingText = full
          }
          onFullTextUpdate?(full)
        }
      }
      let metrics = LLMTurnMetrics(
        backend: raw.backend,
        computeLabel: raw.computeLabel,
        query: raw.query,
        responseText: raw.responseText,
        isWarmPrefix: raw.isWarmPrefix,
        sttLatencyMs: sttLatencyMs,
        prefillTokens: raw.prefillTokens,
        prefillMs: raw.prefillMs,
        ttftMs: raw.ttftMs,
        firstSentenceMs: raw.firstSentenceMs,
        totalMs: raw.totalMs,
        outputTokens: raw.outputTokens,
        peakMemoryMB: raw.peakMemoryMB,
        thermalStateLabel: raw.thermalStateLabel,
        timestamp: raw.timestamp
      )
      results.append(metrics)
      if isAppActive {
        streamingText = metrics.responseText
      } else if !streamingText.isEmpty {
        streamingText = ""
      }
      status = String(
        format: "%@ · TTFT %.0f ms · 1st sent %.0f ms · %.1f tok/s · %@",
        metrics.isWarmPrefix ? "WARM" : "COLD",
        metrics.ttftMs,
        metrics.firstSentenceMs ?? -1,
        metrics.decodeTokPerSec,
        metrics.thermalStateLabel
      )
      return metrics
    } catch {
      status = "Generation error: \(error.localizedDescription)"
      return nil
    }
  }

  func clearResults() {
    results.removeAll()
    pipelineTurns.removeAll()
    streamingText = ""
  }

  func resetConversation() async {
    guard !isGenerating else { return }
    pipelineTurns.removeAll()
    streamingText = ""
    if let backend {
      await backend.resetPrefix()
      if usePrefixCache && loadedBackend != .appleFoundationModels {
        let warm = try? await backend.prewarm(systemPrompt: systemPrompt)
        lastPrewarmMs = warm?.prefillMs
        if let warm {
          status = String(format: "Fresh context (prefix %d tok / %.0f ms).", warm.prefillTokens, warm.prefillMs)
          return
        }
      }
    }
    status = "Conversation cleared (fresh context)."
  }

  func copyMarkdownReport() {
    let device = UIDevice.current.model
    let os = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    var lines: [String] = [
      "### Local LLM Benchmark (\(device), \(os))",
      "",
      "| Backend | Compute | Warm | STT (ms) | Prefill (ms) | **TTFT (ms)** | 1st Sent (ms) | Total (ms) | Tok/s | Peak RAM (MB) | Thermal | Query |",
      "| --- | --- | :---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |",
    ]
    for r in results {
      let sttStr = r.sttLatencyMs.map { String(format: "%.0f", $0) } ?? "—"
      let sentStr = r.firstSentenceMs.map { String(format: "%.0f", $0) } ?? "—"
      lines.append(
        String(
          format: "| `%@` | %@ | %@ | %@ | %.0f | **%.0f** | %@ | %.0f | %.1f | %.1f | %@ | %@ |",
          r.backend.shortName, r.computeLabel, r.isWarmPrefix ? "yes" : "no",
          sttStr, r.prefillMs, r.ttftMs, sentStr, r.totalMs,
          r.decodeTokPerSec, r.peakMemoryMB, r.thermalStateLabel, r.query
        )
      )
    }
    UIPasteboard.general.string = lines.joined(separator: "\n")
    status = "Copied Markdown table to clipboard."
  }

  func copyPipelineMarkdownReport(stt: STTSession, tts: TTSSession) {
    let device = UIDevice.current.model
    let os = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    let sttLabel = stt.loadedModel?.modelName ?? stt.selectedModel.modelName
    let ortLabel = stt.loadedSingleThreadORT ? "1T" : "multi"
    let gateLabel = stt.micGateMode == .rmsGate
      ? String(format: "RMS (%.0f dB, %dms pre)", stt.gateThresholdDB, stt.gatePreRollMs)
      : "Always On"
    let llmLabel = loadedBackend?.shortName ?? selectedBackend.shortName
    let computeLabel = activeComputeTag
    let ttsLabel = tts.loadedBackend?.shortName ?? "Off"
    let ttsCompute = tts.activeComputeTag
    let prewarmLabel = lastPrewarmMs.map { String(format: "%.0f ms", $0) } ?? "—"

    let esc: (String) -> String = { s in
      s.replacingOccurrences(of: "|", with: "\\|")
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var lines: [String] = [
      "### NeuroTorq Voice Pipeline Run (\(device), \(os))",
      "",
      "- **STT:** `\(sttLabel)` · ORT `\(ortLabel)` · Gate `\(gateLabel)` · `\(stt.loadedKeytermCount)` kt",
      "- **LLM:** `\(llmLabel)` (`\(computeLabel)`, `n_gpu=\(activeRuntimeGpuLayers)`, `threads=\(cpuThreads)`, prefix `\(prewarmLabel)`)",
      "- **TTS:** `\(ttsLabel)` (`\(ttsCompute)`, voice `\(tts.selectedVoice)`)",
      "- **Prompt:** \(systemPrompt.count) chars · ~\(systemPrompt.split(whereSeparator: \.isWhitespace).count) words",
    ]

    if !pipelineTurns.isEmpty {
      let ttfas = pipelineTurns.compactMap(\.totalToFirstAudioMs)
      let stts = pipelineTurns.map(\.sttLatencyMs)
      let ttfts = pipelineTurns.map(\.llmTTFTMs)
      let toks = pipelineTurns.map(\.tokPerSec)
      let rams = pipelineTurns.map(\.combinedMemoryMB)
      let avg: ([Double]) -> Double = { arr in arr.isEmpty ? 0 : arr.reduce(0, +) / Double(arr.count) }
      let ttfaSummary = ttfas.isEmpty
        ? "—"
        : String(format: "%.0f ms avg (%.0f–%.0f)", avg(ttfas), ttfas.min() ?? 0, ttfas.max() ?? 0)
      let thermals = Set(pipelineTurns.map(\.thermalState)).sorted().joined(separator: ", ")
      lines.append(String(
        format: "- **Summary (%d turns):** TTFA %@ · STT %.0f ms · TTFT %.0f ms · %.1f tok/s · RAM %.0f–%.0f MB · Thermal: `%@`",
        pipelineTurns.count, ttfaSummary, avg(stts), avg(ttfts), avg(toks),
        rams.min() ?? 0, rams.max() ?? 0, thermals
      ))
    }

    lines.append("")
    lines.append("| # | Query (STT) | Reply | Route | **TTFA (ms)** | STT (ms) | TTFT (ms) | 1st Sent (ms) | LLM Total (ms) | Tok/s | Audio (s) | RAM (MB) | Thermal |")
    lines.append("| :-: | :--- | :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |")

    for (i, t) in pipelineTurns.enumerated() {
      let ttfaStr = t.totalToFirstAudioMs.map { String(format: "**%.0f**", $0) } ?? "—"
      let sentStr = t.llmFirstSentenceMs.map { String(format: "%.0f", $0) } ?? "—"
      let audStr = t.ttsAudioSec.map { String(format: "%.2f", $0) } ?? "—"
      lines.append(String(
        format: "| %d | %@ | %@ | %@ | %@ | %.0f | %.0f | %@ | %.0f | %.1f | %@ | %.0f | `%@` |",
        i + 1, esc(t.query), esc(t.responseText), esc(t.computeTag),
        ttfaStr, t.sttLatencyMs, t.llmTTFTMs, sentStr, t.llmTotalMs,
        t.tokPerSec, audStr, t.combinedMemoryMB, t.thermalState
      ))
    }

    UIPasteboard.general.string = lines.joined(separator: "\n")
    status = "Copied pipeline Markdown report (\(pipelineTurns.count) turns)."
  }
}

private final class PhraseChunkerBox: @unchecked Sendable {
  private var chunker = StreamingPhraseChunker()
  func consume(fullText: String) -> String? { chunker.consume(fullText: fullText) }
  func flushRemainder(fullText: String) -> String? { chunker.flushRemainder(fullText: fullText) }
}
