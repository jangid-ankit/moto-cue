import SwiftUI

@MainActor
final class AppContainer: ObservableObject {
  let stt: STTSession
  let llm: LLMSession
  let tts: TTSSession
  let honda: HondaBTUStore
  let telemetry: TelemetryStore
  let rideVoice: RideVoiceCoordinator

  init() {
    let stt = STTSession()
    let llm = LLMSession()
    let tts = TTSSession()
    let honda = HondaBTUStore()
    let telemetry = TelemetryStore()
    self.stt = stt
    self.llm = llm
    self.tts = tts
    self.honda = honda
    self.telemetry = telemetry
    self.rideVoice = RideVoiceCoordinator(
      stt: stt,
      llm: llm,
      tts: tts,
      honda: honda,
      telemetry: telemetry)
  }
}

@main
struct NeuroTorqV1App: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var app = AppContainer()
  @AppStorage("lab.pipeline.autoLoadOnLaunch") private var autoLoadOnLaunch: Bool = false
  @State private var didAutoLoad = false

  var body: some Scene {
    WindowGroup {
      ContentView(
        stt: app.stt,
        llm: app.llm,
        tts: app.tts,
        honda: app.honda,
        telemetry: app.telemetry,
        rideVoice: app.rideVoice
      )
      .task {
        app.stt.refreshCacheStatus()
        app.llm.downloader.refreshFiles()

        guard autoLoadOnLaunch && !didAutoLoad else { return }
        didAutoLoad = true
        let llmPresent = !app.llm.selectedBackend.requiresDownload
          || app.llm.downloader.isPresent(app.llm.selectedBackend)
        guard llmPresent else { return }
        async let sttTask: Void = app.stt.loadSelectedModel()
        async let llmTask: Void = app.llm.loadSelectedBackend()
        async let ttsTask: Void = app.tts.loadSelectedBackend()
        _ = await (sttTask, llmTask, ttsTask)
      }
    }
  }
}
