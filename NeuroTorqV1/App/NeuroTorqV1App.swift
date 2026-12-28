import SwiftUI

@MainActor
final class AppContainer: ObservableObject {
  let stt: STTSession
  let llm: LLMSession
  let tts: TTSSession
  let honda: HondaBTUStore
  let telemetry: TelemetryStore
  let navigation: NavigationStore
  let rideVoice: RideVoiceCoordinator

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
    self.stt = stt
    self.llm = llm
    self.tts = tts
    self.honda = honda
    self.telemetry = telemetry
    self.navigation = navigation
    self.rideVoice = RideVoiceCoordinator(
      stt: stt,
      llm: llm,
      tts: tts,
      honda: honda,
      telemetry: telemetry,
      navigation: navigation)
  }

  var isAnyLoading: Bool {
    isPreparingStack || stt.isLoading || llm.isLoading || tts.isLoading || llm.isSwitchingCompute
  }

  var isStackReady: Bool {
    stt.isReadyForMic && llm.isReady && tts.isReady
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

  func loadAllModels() async {
    guard !isAnyLoading else { return }
    prepareError = nil
    let layers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: llm.nGpuLayers,
      isRideArmed: rideVoice.isRideVoiceArmed,
      autoSwitchOnBackground: rideVoice.autoSwitchComputeOnBackground,
      isAppActive: UIApplication.shared.applicationState == .active)
    async let sttTask: Void = stt.loadSelectedModel()
    async let llmTask: Void = llm.loadSelectedBackend(runtimeGpuLayersOverride: layers)
    async let ttsTask: Void = tts.loadSelectedBackend()
    _ = await (sttTask, llmTask, ttsTask)
  }

  func downloadAndPrepareAll() async {
    guard !isPreparingStack else { return }
    isPreparingStack = true
    prepareError = nil
    prepareStatus = "Downloading & preparing voice stack…"
    defer {
      isPreparingStack = false
      refreshAssetStatus()
    }

    let layers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: llm.nGpuLayers,
      isRideArmed: rideVoice.isRideVoiceArmed,
      autoSwitchOnBackground: rideVoice.autoSwitchComputeOnBackground,
      isAppActive: UIApplication.shared.applicationState == .active)

    // Download & load STT, TTS, and (GGUF download -> LLM load) concurrently.
    async let sttTask: Void = stt.loadSelectedModel()
    async let ttsTask: Void = tts.loadSelectedBackend()
    let llmOk = await downloadAndLoadLLM(runtimeGpuLayers: layers)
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

  private func downloadAndLoadLLM(runtimeGpuLayers: Int32) async -> Bool {
    if llm.selectedBackend.requiresDownload && !llm.downloader.isPresent(llm.selectedBackend) {
      let downloaded = await llm.downloader.downloadAndWait(llm.selectedBackend)
      guard downloaded else { return false }
    }
    await llm.loadSelectedBackend(runtimeGpuLayersOverride: runtimeGpuLayers)
    return llm.isReady
  }
}

@main
struct NeuroTorqV1App: App {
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
        }
        .task {
          app.refreshAssetStatus()

          guard autoLoadOnLaunch && !didAutoLoad else { return }
          didAutoLoad = true
          let llmPresent = !app.llm.selectedBackend.requiresDownload
            || app.llm.downloader.isPresent(app.llm.selectedBackend)
          guard llmPresent else { return }
          await app.loadAllModels()
        }
    }
  }
}
