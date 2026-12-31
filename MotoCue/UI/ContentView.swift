import SwiftUI

struct ContentView: View {
  let app: AppContainer

  @AppStorage("ui.developerLabEnabled") private var developerLabEnabled: Bool = false
  @AppStorage(SetupReadiness.onboardingDismissedVersionKey) private var onboardingDismissedVersion: Int = 0
  @AppStorage(AppAppearance.storageKey) private var appearanceRaw: String = AppAppearance.system.rawValue
  @AppStorage(AppAppearance.consoleAlwaysDarkKey) private var consoleAlwaysDark: Bool = false
  @Environment(\.scenePhase) private var scenePhase
  @State private var selectedTab: Int = 0
  @State private var showDeveloperLabSheet = false
  @State private var showLiveConsole = false
  @State private var showSetupSheet = false
  @State private var didEvaluateAutoSetup = false

  private var selectedAppearance: AppAppearance {
    AppAppearance(rawValue: appearanceRaw) ?? .system
  }

  var body: some View {
    TabView(selection: $selectedTab) {
      LeanRideView(
        app: app,
        stt: app.stt,
        llm: app.llm,
        tts: app.tts,
        honda: app.honda,
        telemetry: app.telemetry,
        rideVoice: app.rideVoice,
        onOpenLiveConsole: { showLiveConsole = true },
        onOpenDeveloperLab: { showDeveloperLabSheet = true },
        onOpenSetup: { showSetupSheet = true }
      )
      .tabItem {
        Label("Ride", systemImage: "waveform.path.ecg")
      }
      .tag(0)

      NavigationLabView(
        navigation: app.navigation,
        tts: app.tts,
        onOpenLiveConsole: { showLiveConsole = true }
      )
      .tabItem {
        Label("Nav", systemImage: "location.north.line")
      }
      .tag(1)

      BluetoothTelemetryView(
        honda: app.honda,
        telemetry: app.telemetry
      )
      .tabItem {
        Label("Bike & Rides", systemImage: "antenna.radiowaves.left.and.right")
      }
      .tag(2)

      if developerLabEnabled {
        ComponentLabView(
          stt: app.stt,
          llm: app.llm,
          tts: app.tts,
          telemetry: app.telemetry
        )
        .tabItem {
          Label("Lab", systemImage: "slider.horizontal.3")
        }
        .tag(3)

        STTBenchmarkView(session: app.stt)
          .tabItem {
            Label("STT Bench", systemImage: "gauge.with.dots.needle.67percent")
          }
          .tag(4)
      }
    }
    .onAppear {
      app.navigation.setNavTabVisible(selectedTab == 1 && !showLiveConsole)
      app.navigation.setConsoleNavVisible(showLiveConsole)
      maybeAutoPresentSetup(phase: scenePhase)
    }
    .onChange(of: scenePhase) { _, phase in
      maybeAutoPresentSetup(phase: phase)
    }
    .onChange(of: selectedTab) { _, tab in
      app.navigation.setNavTabVisible(tab == 1 && !showLiveConsole)
    }
    .onChange(of: showLiveConsole) { _, open in
      app.navigation.setConsoleNavVisible(open)
      app.navigation.setNavTabVisible(selectedTab == 1 && !open)
    }
    .onChange(of: developerLabEnabled) { _, enabled in
      if !enabled && selectedTab >= 3 {
        selectedTab = 0
      }
    }
    .sheet(isPresented: $showSetupSheet) {
      SetupFlowView(
        app: app,
        stt: app.stt,
        llm: app.llm,
        tts: app.tts,
        downloader: app.llm.downloader,
        honda: app.honda,
        telemetry: app.telemetry,
        navigation: app.navigation,
        spotify: app.spotify
      )
      .preferredColorScheme(selectedAppearance.colorScheme)
    }
    .sheet(isPresented: $showDeveloperLabSheet) {
      DeveloperLabSheet(
        stt: app.stt,
        llm: app.llm,
        tts: app.tts,
        telemetry: app.telemetry
      )
      .preferredColorScheme(selectedAppearance.colorScheme)
    }
    .fullScreenCover(isPresented: $showLiveConsole) {
      LiveConsoleView(
        honda: app.honda,
        telemetry: app.telemetry,
        navigation: app.navigation,
        rideVoice: app.rideVoice,
        llm: app.llm,
        tts: app.tts,
        stt: app.stt
      )
      .preferredColorScheme(consoleAlwaysDark ? .dark : selectedAppearance.colorScheme)
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if !showLiveConsole {
        MetalSwitchPromptBanner(rideVoice: app.rideVoice)
          .padding(.horizontal, 12)
          .padding(.vertical, 6)
      }
    }
    .preferredColorScheme(selectedAppearance.colorScheme)
  }

  private func maybeAutoPresentSetup(phase: ScenePhase) {
    guard !didEvaluateAutoSetup, phase == .active else { return }
    didEvaluateAutoSetup = true
    app.refreshAssetStatus()
    let readiness = SetupReadinessSnapshotBuilder.make(app: app)
    if SetupReadiness.shouldAutoPresent(
      dismissedVersion: onboardingDismissedVersion,
      sceneIsActive: phase == .active,
      hasMissingCoreSetup: readiness.hasMissingCoreSetup
    ) {
      showSetupSheet = true
    }
  }
}

private struct DeveloperLabSheet: View {
  let stt: STTSession
  let llm: LLMSession
  let tts: TTSSession
  let telemetry: TelemetryStore

  @Environment(\.dismiss) private var dismiss
  @State private var selectedLab = 0

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker("Developer Tool", selection: $selectedLab) {
          Text("Component Lab").tag(0)
          Text("STT Bench").tag(1)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
        .padding(.vertical, 8)

        if selectedLab == 0 {
          ComponentLabView(stt: stt, llm: llm, tts: tts, telemetry: telemetry, embedInNavigationStack: false)
        } else {
          STTBenchmarkView(session: stt, embedInNavigationStack: false)
        }
      }
      .navigationTitle("Developer Lab")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") { dismiss() }
            .bold()
        }
      }
    }
  }
}
