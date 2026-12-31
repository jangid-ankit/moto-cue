import SwiftUI

@MainActor
final class AppContainer: ObservableObject {
  let stt: STTSession
  let llm: LLMSession
  let tts: TTSSession
  let honda: HondaBTUStore
  let telemetry: TelemetryStore
  let navigation: NavigationStore
  let spotify: SpotifyStore
  let rideVoice: RideVoiceCoordinator
  let rideLogger: RideSessionLogger

  @Published private(set) var hasCheckedAssets = false
  @Published private(set) var isPreparingStack = false
  @Published private(set) var prepareStatus = ""
  @Published private(set) var prepareError: String?

  init() {
    let stt = STTSession()
    let llm = LLMSession()
    let tts = TTSSession()
    let honda = HondaBTUStore()
    let telemetry = TelemetryStore()
    let navigation = NavigationStore(telemetry: telemetry)
    let spotify = SpotifyStore()
    let rideVoice = RideVoiceCoordinator(
      stt: stt,
      llm: llm,
      tts: tts,
      honda: honda,
      telemetry: telemetry,
      navigation: navigation,
      spotify: spotify)
    let rideLogger = RideSessionLogger()

    self.stt = stt
    self.llm = llm
    self.tts = tts
    self.honda = honda
    self.telemetry = telemetry
    self.navigation = navigation
    self.spotify = spotify
    self.rideVoice = rideVoice
    self.rideLogger = rideLogger

    rideLogger.configureProviders(
      context: { [weak rideVoice, weak stt, weak llm, weak tts, weak telemetry] in
        RideSessionLogger.RideSessionStartContext(
          voiceMode: rideVoice?.audioEngineMode.rawValue ?? "unknown",
          sttModel: stt?.loadedModel?.modelName ?? stt?.selectedModel.modelName ?? "unknown",
          llmBackend: llm?.loadedBackend?.shortName ?? llm?.selectedBackend.shortName ?? "unknown",
          llmNGpuSaved: Int(llm?.nGpuLayers ?? 0),
          llmNGpuRuntime: (llm?.loadedBackend != nil) ? Int(llm?.activeRuntimeGpuLayers ?? 0) : 0,
          ttsBackend: tts?.loadedBackend?.shortName ?? tts?.selectedBackend.shortName ?? "unknown",
          fuelModel: telemetry?.fuelModelMode.rawValue ?? "ols"
        )
      },
      csvRowCount: { [weak telemetry] in
        telemetry?.activeRide?.rowCount
      }
    )
    rideLogger.onSummaryUpdate = { [weak telemetry] summary in
      Task { @MainActor [weak telemetry] in
        telemetry?.handleEventLogSummaryUpdate(summary)
      }
    }

    telemetry.attachRideLogger(rideLogger)
    llm.attachRideLogger(rideLogger)
    navigation.attachRideLogger(rideLogger)
    rideVoice.attachRideLogger(rideLogger)
  }

  var isAnyLoading: Bool {
    isPreparingStack || stt.isLoading || llm.isLoading || tts.isLoading || llm.isSwitchingCompute
  }

  var isStackReady: Bool {
    stt.isReadyForMic && llm.isReady && tts.isReady
  }

  func stackLoadPlan(forceReload: Bool = false) -> StackLoadPlan {
    let layers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: llm.nGpuLayers,
      isRideArmed: rideVoice.isRideVoiceArmed,
      autoSwitchOnBackground: rideVoice.autoSwitchComputeOnBackground,
      isAppActive: UIApplication.shared.applicationState == .active)
    return StackLoadPlan.compute(
      forceReload: forceReload,
      sttReady: stt.isReadyForMic,
      sttLoadedModel: stt.loadedModel,
      sttSelectedModel: stt.selectedModel,
      sttLoadedSingleThreadORT: stt.loadedSingleThreadORT,
      sttSingleThreadORT: stt.singleThreadORT,
      llmReady: llm.isReady,
      llmLoadedBackend: llm.loadedBackend,
      llmSelectedBackend: llm.selectedBackend,
      llmActiveGpuLayers: llm.activeRuntimeGpuLayers,
      llmTargetGpuLayers: layers,
      llmLoadedCpuThreads: llm.loadedCpuThreads,
      llmCpuThreads: llm.cpuThreads,
      ttsReady: tts.isReady,
      ttsLoadedBackend: tts.loadedBackend,
      ttsSelectedBackend: tts.selectedBackend,
      ttsLoadedPhononMimiMode: tts.loadedPhononMimiMode,
      ttsPhononMimiMode: tts.phononMimiMode
    )
  }

  var hasMissingRequiredAssets: Bool {
    guard hasCheckedAssets else { return false }
    let sttMissing = !stt.cachedModels.contains(stt.selectedModel)
    let llmMissing = llm.selectedBackend.requiresDownload && !llm.downloader.isPresent(llm.selectedBackend)
    return sttMissing || llmMissing
  }

  var missingAssetsSummary: String {
    var parts: [String] = []
    if !stt.cachedModels.contains(stt.selectedModel) {
      parts.append("\(stt.selectedModel.shortName) STT")
    }
    if llm.selectedBackend.requiresDownload && !llm.downloader.isPresent(llm.selectedBackend) {
      parts.append("\(llm.selectedBackend.shortName) LLM (\(llm.selectedBackend.sizeLabel))")
    }
    if tts.selectedBackend == .phonon31mANE && !tts.isReady {
      parts.append("Phonon 31m TTS")
    }
    return parts.joined(separator: " · ")
  }

  func refreshAssetStatus() {
    stt.refreshCacheStatus()
    llm.downloader.refreshFiles()
    hasCheckedAssets = true
  }

  func loadAllModels(forceReload: Bool = false) async {
    guard !isAnyLoading else { return }
    prepareError = nil
    let plan = stackLoadPlan(forceReload: forceReload)
    guard plan.needsAnyAction else { return }

    async let sttTask: Void = runSTTPlan(plan.stt)
    async let llmTask: Void = runLLMPlan(plan.llm)
    async let ttsTask: Void = runTTSPlan(plan.tts)
    _ = await (sttTask, llmTask, ttsTask)
  }

  func downloadAndPrepareAll() async {
    guard !isAnyLoading else { return }
    isPreparingStack = true
    prepareError = nil
    prepareStatus = "Downloading & preparing voice stack…"
    defer {
      isPreparingStack = false
      refreshAssetStatus()
    }

    let plan = stackLoadPlan(forceReload: false)
    guard plan.needsAnyAction else {
      prepareStatus = "Voice stack ready."
      return
    }

    // Download & load only missing or drifted STT, TTS, and LLM components concurrently.
    async let sttTask: Void = runSTTPlan(plan.stt)
    async let ttsTask: Void = runTTSPlan(plan.tts)
    let llmOk = await runDownloadAndLLMPlan(plan.llm)
    _ = await (sttTask, ttsTask)

    refreshAssetStatus()
    if !llmOk {
      prepareError = llm.downloader.statusMessage.isEmpty ? llm.status : llm.downloader.statusMessage
      prepareStatus = ""
    } else if !stt.isReadyForMic {
      prepareError = stt.status
      prepareStatus = ""
    } else if !tts.isReady {
      prepareError = tts.status
      prepareStatus = ""
    } else {
      prepareStatus = "Voice stack ready."
    }
  }

  private func runSTTPlan(_ action: StackComponentAction) async {
    if action == .load {
      await stt.loadSelectedModel()
    }
  }

  private func runTTSPlan(_ action: StackComponentAction) async {
    if action == .load {
      await tts.loadSelectedBackend()
    }
  }

  private func runLLMPlan(_ action: LLMStackLoadAction) async {
    switch action {
    case .skip:
      break
    case .switchGpuLayers(let layers):
      await llm.switchRuntimeGpuLayers(layers, reason: "Load All sync")
    case .load(let layers):
      await llm.loadSelectedBackend(runtimeGpuLayersOverride: layers)
    }
  }

  private func runDownloadAndLLMPlan(_ action: LLMStackLoadAction) async -> Bool {
    switch action {
    case .skip:
      return llm.isReady
    case .switchGpuLayers(let layers):
      await llm.switchRuntimeGpuLayers(layers, reason: "Load All sync")
      return llm.isReady
    case .load(let layers):
      return await downloadAndLoadLLM(runtimeGpuLayers: layers)
    }
  }

  private func downloadAndLoadLLM(runtimeGpuLayers: Int32) async -> Bool {
    var effectiveLayers = runtimeGpuLayers
    if llm.selectedBackend.requiresDownload && !llm.downloader.isPresent(llm.selectedBackend) {
      let downloaded = await llm.downloader.downloadAndWait(llm.selectedBackend)
      guard downloaded else { return false }
      // Re-evaluate lock/background state after download completes so we never
      // load Metal GPU while the screen locked during the download.
      effectiveLayers = RideVoicePolicy.effectiveGpuLayers(
        savedGpuLayers: llm.nGpuLayers,
        isRideArmed: rideVoice.isRideVoiceArmed,
        autoSwitchOnBackground: rideVoice.autoSwitchComputeOnBackground,
        isAppActive: UIApplication.shared.applicationState == .active)
    }
    await llm.loadSelectedBackend(runtimeGpuLayersOverride: effectiveLayers)
    return llm.isReady
  }
}

@main
struct MotoCueApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var app = AppContainer()
  @Environment(\.scenePhase) private var scenePhase
  @AppStorage("lab.pipeline.autoLoadOnLaunch") private var autoLoadOnLaunch: Bool = false
  @State private var didAutoLoad = false

  var body: some Scene {
    WindowGroup {
      ContentView(app: app)
        .onChange(of: scenePhase) { _, newPhase in
          app.rideVoice.handleScenePhaseChange(newPhase)
          if newPhase == .active {
            Task { await runAutoLoadIfNeeded(phase: newPhase) }
          }
        }
        .task {
          app.refreshAssetStatus()
          await runAutoLoadIfNeeded(phase: scenePhase)
        }
    }
  }

  @MainActor
  private func runAutoLoadIfNeeded(phase: ScenePhase) async {
    // Only auto-load once the scene is actually active so background BLE wakes
    // never load ~500+ MB models and cold launches don't thrash CPU -> Metal.
    guard autoLoadOnLaunch, !didAutoLoad, phase == .active else { return }
    didAutoLoad = true
    app.refreshAssetStatus()
    let llmPresent = !app.llm.selectedBackend.requiresDownload
      || app.llm.downloader.isPresent(app.llm.selectedBackend)
    guard llmPresent else { return }
    await app.loadAllModels(forceReload: false)
  }
}
