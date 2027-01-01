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

final class BackgroundTaskLease: @unchecked Sendable {
  private let lock = NSLock()
  private var taskId: UIBackgroundTaskIdentifier
  private var onExpire: (@MainActor () -> Void)?

  private init(taskId: UIBackgroundTaskIdentifier, onExpire: (@MainActor () -> Void)?) {
    self.taskId = taskId
    self.onExpire = onExpire
  }

  static func begin(name: String, onExpire: (@MainActor () -> Void)? = nil) -> BackgroundTaskLease {
    let lease = BackgroundTaskLease(taskId: .invalid, onExpire: onExpire)
    weak let weakLease = lease
    let id = UIApplication.shared.beginBackgroundTask(withName: name) {
      // UIKit requires endBackgroundTask(_:) to run synchronously before the
      // expiration handler returns.
      weakLease?.expireSynchronously()
    }
    lease.setTaskId(id)
    return lease
  }

  var isActive: Bool {
    lock.lock()
    defer { lock.unlock() }
    return taskId != .invalid
  }

  private func setTaskId(_ id: UIBackgroundTaskIdentifier) {
    lock.lock()
    taskId = id
    lock.unlock()
  }

  private func expireSynchronously() {
    lock.lock()
    let expiredId = taskId
    taskId = .invalid
    let callback = onExpire
    onExpire = nil
    lock.unlock()
    guard expiredId != .invalid else { return }
    UIApplication.shared.endBackgroundTask(expiredId)
    if let callback {
      Task { @MainActor in callback() }
    }
  }

  func end() {
    lock.lock()
    let endedId = taskId
    taskId = .invalid
    onExpire = nil
    lock.unlock()
    guard endedId != .invalid else { return }
    UIApplication.shared.endBackgroundTask(endedId)
  }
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
  private static let keySystemPromptMigrationVersion = "lab.llm.systemPromptMigrationVersion"
  private static let currentSystemPromptMigrationVersion = 2
  private static let keyUsePrefixCache = "lab.llm.usePrefixCache"
  private static let keyMaxTokens = "lab.llm.maxTokens"
  private static let keyNGpuLayers = "lab.llm.nGpuLayers"
  private static let keyCpuThreads = "lab.llm.cpuThreads"

  init() {
    let d = UserDefaults.standard
    if let raw = d.string(forKey: Self.keySelectedBackend), let backend = LLMBackendKind(rawValue: raw) {
      selectedBackend = backend
    }
    if d.integer(forKey: Self.keySystemPromptMigrationVersion) < Self.currentSystemPromptMigrationVersion {
      systemPrompt = LLMConfig.defaultSystemPrompt
      d.set(LLMConfig.defaultSystemPrompt, forKey: Self.keySystemPrompt)
      d.set(Self.currentSystemPromptMigrationVersion, forKey: Self.keySystemPromptMigrationVersion)
    } else if let savedPrompt = d.string(forKey: Self.keySystemPrompt) {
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
  @Published private(set) var loadedCpuThreads: Int32?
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
  private var runtimeCoalescer = LLMRuntimeCoalescer()
  private var backgroundLease: BackgroundTaskLease?
  private var currentTurnAccumulatedText: String = ""
  private var activeTurnID: UUID?
  private var cancelledTurnID: UUID?
  private var cancelEpoch: UInt64 = 0
  private weak var rideLogger: RideSessionLogger?
  private var isAppActive: Bool { UIApplication.shared.applicationState == .active }

  func attachRideLogger(_ logger: RideSessionLogger) {
    rideLogger = logger
  }

  private static let switchTimeFormatter: DateFormatter = {
    let fmt = DateFormatter()
    fmt.dateFormat = "HH:mm:ss"
    return fmt
  }()

  var hasOrLoadingGGUF: Bool {
    loadedBackend?.requiresDownload == true
      || ((isLoading || isSwitchingCompute) && selectedBackend.requiresDownload)
  }

  func beginBackgroundLeaseIfNeeded(name: String) {
    guard hasOrLoadingGGUF || backgroundLease?.isActive == true else { return }
    guard backgroundLease?.isActive != true else { return }
    backgroundLease = BackgroundTaskLease.begin(name: name) { [weak self] in
      self?.backgroundLease = nil
    }
  }

  func releaseBackgroundLeaseIfIdle() {
    guard runtimeCoalescer.shouldReleaseBackgroundLease(
      isLoading: isLoading,
      isSwitchingCompute: isSwitchingCompute
    ) else { return }
    backgroundLease?.end()
    backgroundLease = nil
  }

  nonisolated static func normalizedComputeTag(from computeLabel: String, fallback: String) -> String {
    LLMComputeTag.normalized(from: computeLabel, fallback: fallback)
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

    var targetLayers = runtimeGpuLayersOverride ?? nGpuLayers
    if kind.requiresDownload && !isAppActive {
      targetLayers = 0
    }
    let requestedThreads = cpuThreads
    isLoading = true
    await unloadCurrent()
    let loadComputeLabel = kind.requiresDownload ? (targetLayers == 0 ? "CPU" : "Metal GPU") : kind.computeTag
    status = "Loading \(kind.shortName) (\(loadComputeLabel))…"

    let instance: any LLMGenerating
    switch kind {
    case .llamaLFM3Q4_0, .llamaLFM3Q4_K_M:
      instance = LlamaLFM3Backend(kind: kind)
    case .appleFoundationModels:
      instance = FoundationModelsBackend()
    }

    var followUpAction: PendingRuntimeAction?

    do {
      let modelPath = downloader.fileURL(for: kind)?.path
      let loaded = try await instance.load(modelPath: modelPath, config: makeConfig(nGpuLayers: targetLayers))

      // If the device entered background/lock mid-load, skip Metal prewarm entirely
      // to avoid GPU background command errors (Error 6) and wasted prefill work.
      if let pending = runtimeCoalescer.pending {
        switch pending {
        case .unloadIdle(let reason):
          runtimeCoalescer.clear()
          instance.requestCancel()
          await instance.unload()
          backend = nil
          loadedBackend = nil
          loadedCpuThreads = nil
          lastPrewarmMs = nil
          currentMemoryMB = MemorySampler.currentFootprintMB()
          recordComputeSwitch("Unloaded · \(reason)")
          status = "LLM unloaded (\(reason))"
          isLoading = false
          releaseBackgroundLeaseIfIdle()
          return
        case .switchGpuLayers(let pendingLayers, _):
          if kind.requiresDownload && pendingLayers != targetLayers {
            runtimeCoalescer.clear()
            followUpAction = pending
            backend = instance
            loadedBackend = kind
            loadedCpuThreads = requestedThreads
            activeRuntimeGpuLayers = targetLayers
            lastLoadMs = loaded.loadMs
            modelMemoryDeltaMB = loaded.memDeltaMB
            currentMemoryMB = loaded.totalMemMB
            isLoading = false
          }
        }
      }

      if followUpAction == nil {
        backend = instance
        loadedBackend = kind
        loadedCpuThreads = kind.requiresDownload ? requestedThreads : nil
        activeRuntimeGpuLayers = targetLayers
        lastLoadMs = loaded.loadMs
        modelMemoryDeltaMB = loaded.memDeltaMB
        currentMemoryMB = loaded.totalMemMB

        let skipUnsafeMetalPrewarm = kind.requiresDownload && targetLayers > 0 && !isAppActive
        if usePrefixCache && kind != .appleFoundationModels && !skipUnsafeMetalPrewarm {
          status = "Prewarming KV cache prefix…"
          let warm = try await instance.prewarm(systemPrompt: systemPrompt)
          lastPrewarmMs = warm.prefillMs
          status = String(
            format: "Ready: %@ %@ (load %.0f ms, prefix %d tok / %.0f ms, +%.0f MB)",
            kind.shortName, loadComputeLabel, loaded.loadMs, warm.prefillTokens, warm.prefillMs, loaded.memDeltaMB
          )
        } else if skipUnsafeMetalPrewarm {
          lastPrewarmMs = nil
          followUpAction = .switchGpuLayers(0, reason: "Entered background mid-load")
        } else {
          lastPrewarmMs = nil
          status = String(
            format: "Ready: %@ %@ (load %.0f ms, +%.0f MB)",
            kind.shortName, loadComputeLabel, loaded.loadMs, loaded.memDeltaMB
          )
        }
      }
    } catch {
      loadedBackend = nil
      loadedCpuThreads = nil
      backend = nil
      runtimeCoalescer.clear()
      status = "Load failed: \(error.localizedDescription)"
    }

    isLoading = false
    let nextAction = followUpAction ?? runtimeCoalescer.takePending()
    if let nextAction {
      await performRuntimeAction(nextAction)
    } else {
      releaseBackgroundLeaseIfIdle()
    }
  }

  /// Safely quiesces an active Metal/CPU model and reloads with `targetLayers` without modifying
  /// the user's saved `nGpuLayers` preference. Coalesces overlapping requests so lock-screen
  /// transitions are never dropped while a load or previous switch is in flight.
  func switchRuntimeGpuLayers(_ targetLayers: Int32, reason: String) async {
    let action = PendingRuntimeAction.switchGpuLayers(targetLayers, reason: reason)
    if isLoading || isSwitchingCompute {
      runtimeCoalescer.enqueue(action)
      return
    }
    await performRuntimeAction(action)
  }

  /// Unloads a resident GGUF model when entering idle background (Ride Voice off & mic off)
  /// instead of wastefully reloading onto CPU before iOS suspends the app.
  func requestIdleUnload(reason: String) async {
    let action = PendingRuntimeAction.unloadIdle(reason: reason)
    if isLoading || isSwitchingCompute {
      runtimeCoalescer.enqueue(action)
      if isGenerating {
        backend?.requestCancel()
      }
      return
    }
    await performRuntimeAction(action)
  }

  private func performRuntimeAction(_ initialAction: PendingRuntimeAction) async {
    guard !isSwitchingCompute else {
      runtimeCoalescer.enqueue(initialAction)
      return
    }

    isSwitchingCompute = true
    defer {
      isSwitchingCompute = false
      releaseBackgroundLeaseIfIdle()
    }

    var nextAction: PendingRuntimeAction? = initialAction
    while let action = nextAction {
      nextAction = nil
      switch action {
      case .unloadIdle(let reason):
        runtimeCoalescer.clear()
        guard loadedBackend?.requiresDownload == true else {
          break
        }
        await unloadCurrent()
        recordComputeSwitch("Unloaded · \(reason)")
        status = "LLM unloaded (\(reason))"

      case .switchGpuLayers(let targetLayers, let reason):
        guard let activeBackendKind = self.loadedBackend, activeBackendKind.requiresDownload else {
          runtimeCoalescer.clear()
          break
        }
        if activeRuntimeGpuLayers == targetLayers {
          if let pending = runtimeCoalescer.takePending() {
            nextAction = pending
          }
          continue
        }
        guard let modelPath = downloader.fileURL(for: activeBackendKind)?.path else {
          runtimeCoalescer.clear()
          break
        }

        if isGenerating {
          backend?.requestCancel()
        }
        await backend?.unload()
        backend = nil

        let label = targetLayers == 0 ? "CPU" : "Metal GPU"
        let requestedThreads = cpuThreads
        status = "Switching to \(label) (\(reason))…"

        let instance = LlamaLFM3Backend(kind: activeBackendKind)
        do {
          let loaded = try await instance.load(modelPath: modelPath, config: makeConfig(nGpuLayers: targetLayers))

          switch runtimeCoalescer.resolveAfterLoad(
            loadedLayers: targetLayers,
            usePrefixCache: usePrefixCache,
            isAppActive: isAppActive
          ) {
          case .unloadForIdle(let unloadReason):
            instance.requestCancel()
            await instance.unload()
            self.loadedBackend = nil
            self.loadedCpuThreads = nil
            self.lastPrewarmMs = nil
            self.currentMemoryMB = MemorySampler.currentFootprintMB()
            recordComputeSwitch("Unloaded · \(unloadReason)")
            status = "LLM unloaded (\(unloadReason))"
            continue
          case .reloadForSwitch(let pendingSwitch):
            instance.requestCancel()
            await instance.unload()
            nextAction = pendingSwitch
            continue
          case .keepLoaded(let shouldPrewarm):
            backend = instance
            loadedCpuThreads = requestedThreads
            activeRuntimeGpuLayers = targetLayers
            lastLoadMs = loaded.loadMs
            modelMemoryDeltaMB = loaded.memDeltaMB
            currentMemoryMB = loaded.totalMemMB

            if shouldPrewarm {
              let warm = try await instance.prewarm(systemPrompt: systemPrompt)
              lastPrewarmMs = warm.prefillMs
            }
            recordComputeSwitch("\(label) · \(reason)")
            status = "\(label) ready (\(reason))"
          }
        } catch {
          self.loadedBackend = nil
          self.loadedCpuThreads = nil
          self.backend = nil
          runtimeCoalescer.clear()
          recordComputeSwitch("Failed -> \(label) (\(reason))")
          status = "Compute switch failed: \(error.localizedDescription)"
          break
        }

        if let pending = runtimeCoalescer.takePending() {
          nextAction = pending
        }
      }
    }
  }

  func recordComputeSwitch(_ summary: String) {
    lastComputeSwitch = summary
    let line = "\(Self.switchTimeFormatter.string(from: Date()))  \(summary)"
    computeSwitchLog.insert(line, at: 0)
    if computeSwitchLog.count > 6 {
      computeSwitchLog.removeLast()
    }
    print("COMPUTE_SWITCH: \(line)")
    let appState: String
    switch UIApplication.shared.applicationState {
    case .active: appState = "active"
    case .inactive: appState = "inactive"
    case .background: appState = "background"
    @unknown default: appState = "unknown"
    }
    let isUnload = summary.lowercased().contains("unload")
    rideLogger?.recordComputeSwitch(RideComputeSwitchPayload(
      summary: summary,
      reason: summary,
      fromGpuLayers: nil,
      toGpuLayers: isUnload ? nil : Int(activeRuntimeGpuLayers),
      action: isUnload ? "unloadIdle" : "switch",
      appState: appState,
      loadMs: isUnload ? nil : lastLoadMs
    ))
  }

  func prewarmPrefix() async {
    guard let backend, !isGenerating && !isLoading && !isSwitchingCompute else { return }
    if loadedBackend?.requiresDownload == true && activeRuntimeGpuLayers > 0 && !isAppActive {
      return
    }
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
    if let nextAction = runtimeCoalescer.takePending() {
      await performRuntimeAction(nextAction)
    } else {
      releaseBackgroundLeaseIfIdle()
    }
  }

  func unloadCurrent() async {
    if let backend {
      backend.requestCancel()
      await backend.unload()
    }
    backend = nil
    loadedBackend = nil
    loadedCpuThreads = nil
    lastPrewarmMs = nil
    streamingText = ""
    currentMemoryMB = MemorySampler.currentFootprintMB()
  }

  func cancelGeneration() {
    cancelEpoch &+= 1
    cancelledTurnID = activeTurnID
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
        navSnapshot: navigation?.currentSnapshot)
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
  @discardableResult
  func handlePipelineTranscript(
    _ text: String,
    sttLatencyMs: Double,
    tts: TTSSession? = nil,
    telemetry: TelemetryStore? = nil,
    navigation: NavigationStore? = nil,
    spotify: SpotifyStore? = nil,
    conversationHistory: [ConversationTurn] = [],
    configureAudioSessionForTTS: Bool = true,
    onBeforeTTSSpeak: (() async -> Void)? = nil,
    onAutoCloseTurn: (() -> Void)? = nil,
    muteMic: ((Bool) -> Void)? = nil
  ) async -> ConversationTurn? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if DeterministicIntentRouter.isFillerOnlyUtterance(trimmed) {
      print("PIPELINE: ignored filler fragment: \(trimmed)")
      if isAppActive { status = "Ignored filler: \"\(trimmed)\"" }
      return nil
    }
    guard !isGenerating else {
      print("PIPELINE: skipped overlapping transcript while generating: \(trimmed)")
      return nil
    }

    let utilityAnswer = DeterministicIntentRouter.tryUtilityAnswer(query: trimmed)
    let navIntent = utilityAnswer == nil ? navigation.flatMap { nav in
      DeterministicIntentRouter.tryNavigationIntent(
        query: trimmed,
        navSnapshot: nav.currentSnapshot,
        etaDate: nav.etaDate,
        lastSpokenCue: nav.lastSpokenCue?.text,
        homeDestination: telemetry?.homeDestination)
    } : nil
    let spotifyIntent = (utilityAnswer == nil && navIntent == nil) ? spotify.flatMap { store in
      DeterministicIntentRouter.trySpotifyIntent(
        query: trimmed,
        isConnected: store.isConnected,
        playlists: store.playlists
      )
    } : nil
    let snap = telemetry?.liveSnapshot
    let rides = telemetry?.rides ?? []
    var spotifyDeterministic: DeterministicAnswer?
    var poiDeterministic: DeterministicAnswer?
    var dynamicPOIContext: String?

    if let spotifyIntent, let spotify {
      let cmd = spotifyIntent.command
      if cmd.shouldAutoCloseTurn {
        onAutoCloseTurn?()
      }
      let result = await spotify.execute(cmd)
      switch result {
      case .success(let outcome):
        if cmd.isSilentExecute {
          let memMB = MemorySampler.currentFootprintMB()
          let thermal = ThermalHelper.label()
          let route = "Fast-Path (\(cmd.intentName)) · silent"
          let replyText = outcome.spokenMessage ?? cmd.defaultSuccessMessage
          let record = PipelineTurnRecord(
            query: trimmed,
            responseText: replyText,
            sttLatencyMs: sttLatencyMs,
            llmTTFTMs: 0,
            llmFirstSentenceMs: 0,
            llmTotalMs: 0,
            ttsTTFAMs: nil,
            ttsAudioSec: nil,
            tokPerSec: 0,
            combinedMemoryMB: memMB,
            thermalState: thermal,
            computeTag: route,
            usedFastPath: true
          )
          pipelineTurns.append(record)
          rideLogger?.recordVoiceTurn(RideVoiceTurnPayload(
            query: trimmed,
            reply: replyText,
            route: route,
            usedFastPath: true,
            cancelled: false,
            sttMs: sttLatencyMs,
            llmTtftMs: 0,
            llmFirstSentMs: 0,
            llmTotalMs: 0,
            ttsTtfaMs: nil,
            ttsAudioSec: nil,
            tokPerSec: 0,
            memFootprintMB: (memMB * 10.0).rounded() / 10.0,
            thermalState: thermal,
            telemetrySnapshot: telemetry?.eventLogSnapshot,
            navSnapshot: navigation.map { nav in
              let s = nav.currentSnapshot
              return RideNavSnapshotPayload(
                active: s.active,
                dest: s.active ? s.dest : nil,
                etaMin: s.active ? s.etaMin : nil,
                remKm: s.active ? s.remKm : nil,
                nextDistM: s.active ? s.nextDistM : nil,
                jamAheadKm: s.active ? s.jamAheadKm : nil,
                onFlyover: s.active ? s.onFlyover : nil
              )
            },
            historyTurns: conversationHistory.count
          ))
          if isAppActive {
            status = String(format: "Fast-Path (silent): %.0f ms (%@)", sttLatencyMs, cmd.intentName)
          }
          return ConversationTurn(user: trimmed, assistant: replyText)
        } else {
          spotifyDeterministic = DeterministicAnswer(
            intent: cmd.intentName,
            text: outcome.spokenMessage ?? outcome.playbackState?.spokenSummary() ?? "Done."
          )
        }
      case .failure(let error):
        rideLogger?.recordError(subsystem: "spotify", message: error.localizedDescription, recoverable: true)
        spotifyDeterministic = DeterministicAnswer(
          intent: "spotify_error",
          text: error.spokenMessage
        )
      }
    }

    if utilityAnswer == nil && navIntent == nil && spotifyDeterministic == nil,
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

    let deterministic = utilityAnswer ?? navIntent?.answer ?? spotifyDeterministic ?? poiDeterministic ?? snap.flatMap {
      DeterministicIntentRouter.tryDeterministicAnswer(
        query: trimmed,
        snap: $0,
        recentRides: rides,
        deferToPromptWhenDisconnected: true)
    }

    if deterministic == nil && !isReady {
      status = "LLM not ready for query: \(trimmed)"
      return nil
    }

    let turnCancelEpoch = cancelEpoch
    let turnClockStart = Date()
    let firstAudioBox = FirstAudioTimestampBox()
    let ttsAvailable = tts?.isReady == true
    let turnTelSnap = telemetry?.eventLogSnapshot
    let turnNavSnap = navigation.map { nav in
      let s = nav.currentSnapshot
      return RideNavSnapshotPayload(
        active: s.active,
        dest: s.active ? s.dest : nil,
        etaMin: s.active ? s.etaMin : nil,
        remKm: s.active ? s.remKm : nil,
        nextDistM: s.active ? s.nextDistM : nil,
        jamAheadKm: s.active ? s.jamAheadKm : nil,
        onFlyover: s.active ? s.onFlyover : nil
      )
    }

    var liveTTS: (any TTSLiveStream)?
    var didMuteMic = false
    defer {
      let wasCancelled = Task.isCancelled || self.cancelEpoch != turnCancelEpoch
      if !wasCancelled {
        tts?.finishLiveSpeakingState()
        if didMuteMic {
          muteMic?(false)
        }
      }
    }

    if ttsAvailable, let tts {
      muteMic?(true)
      didMuteMic = true
      await onBeforeTTSSpeak?()
      guard !Task.isCancelled && self.cancelEpoch == turnCancelEpoch else { return nil }
      if isAppActive {
        status = "1/4 Opening \(tts.loadedBackend?.shortName ?? "TTS") stream…"
      }
      do {
        liveTTS = try await tts.openLiveStream(configureAudioSession: configureAudioSessionForTTS) {
          firstAudioBox.recordIfUnset(sttLatencyMs + Date().timeIntervalSince(turnClockStart) * 1000.0)
        }
      } catch {
        status = "TTS open error: \(error.localizedDescription)"
        rideLogger?.recordError(subsystem: "tts", message: error.localizedDescription, recoverable: true)
        liveTTS = nil
      }
      if Task.isCancelled || self.cancelEpoch != turnCancelEpoch {
        await liveTTS?.cancel()
        return nil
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
        if !Task.isCancelled && self.cancelEpoch == turnCancelEpoch {
          let drainTimeout = max(3.0, summary.totalAudioSec + 2.0)
          _ = await tts?.player.waitUntilDrained(timeoutSeconds: drainTimeout)
          if configureAudioSessionForTTS && !Task.isCancelled && self.cancelEpoch == turnCancelEpoch {
            try? await Task.sleep(nanoseconds: 250_000_000)
          }
        }
      }

      let fastCancelled = Task.isCancelled || self.cancelEpoch != turnCancelEpoch
      let ttfa = firstAudioBox.value
      let memMB = MemorySampler.currentFootprintMB()
      let thermal = ThermalHelper.label()
      rideLogger?.recordVoiceTurn(RideVoiceTurnPayload(
        query: trimmed,
        reply: deterministic.text,
        route: "Fast-Path (\(deterministic.intent))",
        usedFastPath: true,
        cancelled: fastCancelled,
        sttMs: sttLatencyMs,
        llmTtftMs: 0,
        llmFirstSentMs: 0,
        llmTotalMs: initialRecord.llmTotalMs,
        ttsTtfaMs: ttfa,
        ttsAudioSec: ttsAudioSec,
        tokPerSec: 0,
        memFootprintMB: (memMB * 10.0).rounded() / 10.0,
        thermalState: thermal,
        telemetrySnapshot: turnTelSnap,
        navSnapshot: turnNavSnap,
        historyTurns: conversationHistory.count
      ))
      guard !fastCancelled else { return nil }
      if let navCommand = navIntent?.command, let navigation {
        Task { @MainActor in
          navigation.execute(navCommand)
        }
      }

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
        combinedMemoryMB: memMB,
        thermalState: thermal,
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
      return ConversationTurn(user: trimmed, assistant: deterministic.text)
    }

    // Standard LFM3 / FM path with ephemeral bike telemetry + compact nav JSON + optional POI context
    let fallbackSnap = LiveContextSnapshot(
      connected: false, riding: false, fuelModel: .ols, latest: nil,
      remainingFuelL: 0, tankCapacityL: 15.0, estRangeKm: nil,
      rideDistanceKm: 0, rideFuelUsedL: 0, rideDurationSec: 0,
      rideAvgKmpl: nil, rideAvgRpm: nil, milOn: nil, dtcCount: nil, milDistanceKm: nil, sweepHz: 0
    )
    let computedContext = BikePromptFormatter.buildEphemeralTurnContext(
      query: trimmed,
      snap: telemetry?.liveSnapshot ?? fallbackSnap,
      ringBuffer: telemetry?.ringBuffer ?? TelemetryRingBuffer(),
      recentRides: telemetry?.rides ?? [],
      navSnapshot: navigation?.currentSnapshot,
      poiContext: dynamicPOIContext ?? navigation?.currentPOIPromptBlock(),
      spotifyNowPlaying: spotify?.isConnected == true ? spotify?.lastPlaybackState : nil,
      priorQueries: conversationHistory.map(\.user))
    let turnContext: String?
    if let computedContext {
      turnContext = computedContext
    } else if telemetry != nil || navigation != nil {
      turnContext = "CONTEXT: No matching bike telemetry, navigation, or media data for this utterance. If unclear or off-topic, ask the rider to repeat briefly; NEVER invent numbers, speeds, distances, or stats."
    } else {
      turnContext = nil
    }

    let chunkerBox = PhraseChunkerBox()
    let activeTTS = liveTTS
    if isAppActive {
      status = "2/4 Generating reply…"
    }

    guard let metrics = await runSingle(
      query: trimmed,
      turnContext: turnContext,
      history: conversationHistory,
      sttLatencyMs: sttLatencyMs,
      onFullTextUpdate: { [weak self] full in
        guard let self, let activeTTS, !Task.isCancelled, self.cancelEpoch == turnCancelEpoch else { return }
        if let phrase = chunkerBox.consume(fullText: full) {
          activeTTS.enqueue(phrase)
        }
      }
    ), !Task.isCancelled, self.cancelEpoch == turnCancelEpoch else {
      await liveTTS?.cancel()
      rideLogger?.recordVoiceTurn(RideVoiceTurnPayload(
        query: trimmed,
        reply: streamingText,
        route: activeComputeTag,
        usedFastPath: false,
        cancelled: true,
        sttMs: sttLatencyMs,
        llmTtftMs: nil,
        llmFirstSentMs: nil,
        llmTotalMs: Date().timeIntervalSince(turnClockStart) * 1000.0,
        ttsTtfaMs: firstAudioBox.value,
        ttsAudioSec: nil,
        tokPerSec: nil,
        memFootprintMB: (MemorySampler.currentFootprintMB() * 10.0).rounded() / 10.0,
        thermalState: ThermalHelper.label(),
        telemetrySnapshot: turnTelSnap,
        navSnapshot: turnNavSnap,
        historyTurns: conversationHistory.count
      ))
      return nil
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
      if !Task.isCancelled && self.cancelEpoch == turnCancelEpoch {
        if let remainder = chunkerBox.flushRemainder(fullText: metrics.responseText) {
          liveTTS.enqueue(remainder)
        }
        if isAppActive { status = "3/4 Waiting for TTS synth…" }
        let summary = await liveTTS.finish()
        ttsAudioSec = summary.totalAudioSec
        if !Task.isCancelled && self.cancelEpoch == turnCancelEpoch {
          let drainTimeout = max(3.0, summary.totalAudioSec + 2.0)
          if isAppActive {
            status = String(format: "4/4 Playing %.1fs audio…", summary.totalAudioSec)
          }
          _ = await tts?.player.waitUntilDrained(timeoutSeconds: drainTimeout)
          if configureAudioSessionForTTS && !Task.isCancelled && self.cancelEpoch == turnCancelEpoch {
            try? await Task.sleep(nanoseconds: 250_000_000)
          }
        }
      } else {
        await liveTTS.cancel()
      }
    }

    let llmCancelled = Task.isCancelled || self.cancelEpoch != turnCancelEpoch
    let totalToFirstAudio = firstAudioBox.value
    let computeTag = Self.normalizedComputeTag(from: metrics.computeLabel, fallback: activeComputeTag)
    rideLogger?.recordVoiceTurn(RideVoiceTurnPayload(
      query: trimmed,
      reply: metrics.responseText,
      route: computeTag,
      usedFastPath: false,
      cancelled: llmCancelled,
      sttMs: sttLatencyMs,
      llmTtftMs: metrics.ttftMs,
      llmFirstSentMs: metrics.firstSentenceMs,
      llmTotalMs: metrics.totalMs,
      ttsTtfaMs: totalToFirstAudio,
      ttsAudioSec: ttsAudioSec,
      tokPerSec: metrics.decodeTokPerSec,
      memFootprintMB: (metrics.peakMemoryMB * 10.0).rounded() / 10.0,
      thermalState: metrics.thermalStateLabel,
      telemetrySnapshot: turnTelSnap,
      navSnapshot: turnNavSnap,
      historyTurns: conversationHistory.count
    ))
    guard !llmCancelled else { return nil }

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
      computeTag: computeTag,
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
    return ConversationTurn(user: trimmed, assistant: metrics.responseText)
  }

  private func runSingle(
    query: String,
    turnContext: String? = nil,
    history: [ConversationTurn] = [],
    sttLatencyMs: Double? = nil,
    onFullTextUpdate: ((String) -> Void)? = nil
  ) async -> LLMTurnMetrics? {
    guard let backend, !isGenerating else { return nil }
    let turnID = UUID()
    activeTurnID = turnID
    isGenerating = true
    currentTurnAccumulatedText = ""
    if isAppActive || !streamingText.isEmpty {
      streamingText = ""
    }
    defer {
      if activeTurnID == turnID {
        activeTurnID = nil
      }
      if cancelledTurnID == turnID {
        cancelledTurnID = nil
      }
      isGenerating = false
      currentTurnAccumulatedText = ""
      currentMemoryMB = MemorySampler.currentFootprintMB()
    }

    do {
      let raw = try await backend.generate(query: query, turnContext: turnContext, history: history, config: currentConfig) { [weak self] delta in
        Task { @MainActor in
          guard let self, self.activeTurnID == turnID, self.cancelledTurnID != turnID else { return }
          self.currentTurnAccumulatedText += delta
          let full = self.currentTurnAccumulatedText
          if self.isAppActive {
            self.streamingText = full
          }
          onFullTextUpdate?(full)
        }
      }
      if cancelledTurnID == turnID || Task.isCancelled {
        return nil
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
      rideLogger?.recordError(subsystem: "llm", message: error.localizedDescription, recoverable: true)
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
      "### moto-cue Voice Pipeline Run (\(device), \(os))",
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

@MainActor
private final class PhraseChunkerBox {
  private var chunker = StreamingPhraseChunker()
  func consume(fullText: String) -> String? { chunker.consume(fullText: fullText) }
  func flushRemainder(fullText: String) -> String? { chunker.flushRemainder(fullText: fullText) }
}

private final class FirstAudioTimestampBox: @unchecked Sendable {
  private let lock = NSLock()
  private var _value: Double?

  func recordIfUnset(_ elapsedMs: Double) {
    lock.lock()
    if _value == nil { _value = elapsedMs }
    lock.unlock()
  }

  var value: Double? {
    lock.lock()
    defer { lock.unlock() }
    return _value
  }
}
