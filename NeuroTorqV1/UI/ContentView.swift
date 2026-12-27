import SwiftUI

struct ContentView: View {
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var rideVoice: RideVoiceCoordinator

  @State private var selectedTab: Int = 0

  var body: some View {
    TabView(selection: $selectedTab) {
      RidePipelineView(
        stt: stt,
        llm: llm,
        tts: tts,
        honda: honda,
        telemetry: telemetry,
        rideVoice: rideVoice
      )
      .tabItem {
        Label("Ride", systemImage: "waveform.path.ecg")
      }
      .tag(0)

      BluetoothTelemetryView(
        honda: honda,
        telemetry: telemetry,
        rideVoice: rideVoice
      )
      .tabItem {
        Label("Bike & OBD2", systemImage: "antenna.radiowaves.left.and.right")
      }
      .tag(1)

      ComponentLabView(
        stt: stt,
        llm: llm,
        tts: tts,
        telemetry: telemetry
      )
      .tabItem {
        Label("Lab", systemImage: "slider.horizontal.3")
      }
      .tag(2)

      STTBenchmarkView(session: stt)
        .tabItem {
          Label("STT Bench", systemImage: "gauge.with.dots.needle.67percent")
        }
        .tag(3)
    }
  }
}
