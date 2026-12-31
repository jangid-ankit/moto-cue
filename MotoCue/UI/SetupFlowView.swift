import AVFoundation
import CoreBluetooth
import CoreLocation
import SwiftUI
import UIKit

/// Reads live OS permission states without triggering prompts or background wakes.
/// Only creates a transient `CBCentralManager` when the rider explicitly taps "Allow Bluetooth".
@MainActor
final class SetupPermissionsObserver: NSObject, ObservableObject, CBCentralManagerDelegate {
  @Published private(set) var micState: SetupPermissionState = .notDetermined
  @Published private(set) var bluetoothState: SetupPermissionState = .notDetermined

  private var btPromptManager: CBCentralManager?

  override init() {
    super.init()
    refresh()
  }

  func refresh() {
    micState = Self.currentMicState()
    bluetoothState = Self.currentBluetoothState()
  }

  func requestMic() async {
    let granted = await AVAudioApplication.requestRecordPermission()
    micState = granted ? .granted : .denied
  }

  func requestBluetoothIfNeeded() {
    let auth = CBCentralManager.authorization
    guard auth == .notDetermined else {
      refresh()
      return
    }
    // Never supply restoration ID here; this is an explicit foreground user action.
    btPromptManager = CBCentralManager(delegate: self, queue: .main, options: [
      CBCentralManagerOptionShowPowerAlertKey: true,
    ])
  }

  nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
    let state = central.state
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.refresh()
      if state == .poweredOff {
        self.bluetoothState = .poweredOff
      }
      if CBCentralManager.authorization != .notDetermined {
        self.btPromptManager = nil
      }
    }
  }

  static func currentMicState() -> SetupPermissionState {
    switch AVAudioApplication.shared.recordPermission {
    case .granted: return .granted
    case .denied: return .denied
    case .undetermined: return .notDetermined
    @unknown default: return .notDetermined
    }
  }

  static func currentLocationState(_ status: CLAuthorizationStatus) -> SetupPermissionState {
    switch status {
    case .authorizedAlways: return .always
    case .authorizedWhenInUse: return .whenInUse
    case .denied: return .denied
    case .restricted: return .restricted
    case .notDetermined: return .notDetermined
    @unknown default: return .notDetermined
    }
  }

  static func currentBluetoothState() -> SetupPermissionState {
    switch CBCentralManager.authorization {
    case .allowedAlways: return .granted
    case .denied: return .denied
    case .restricted: return .restricted
    case .notDetermined: return .notDetermined
    @unknown default: return .notDetermined
    }
  }

  static func openAppSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    UIApplication.shared.open(url)
  }
}

/// Pure helper to construct a `SetupReadiness` snapshot from live app stores.
/// Never reads `TelemetryDisplayClock` or `MicMeterState` (ADR-005).
@MainActor
enum SetupReadinessSnapshotBuilder {
  static func make(
    app: AppContainer,
    micState: SetupPermissionState? = nil,
    bluetoothState: SetupPermissionState? = nil
  ) -> SetupReadiness {
    let resolvedMic = micState ?? SetupPermissionsObserver.currentMicState()
    let resolvedBT = bluetoothState ?? SetupPermissionsObserver.currentBluetoothState()
    let locationState = SetupPermissionsObserver.currentLocationState(app.navigation.locationAuthStatus)
    let sttPresent = app.stt.cachedModels.contains(app.stt.selectedModel) || app.stt.isReadyForMic
    let llmPresent = !app.llm.selectedBackend.requiresDownload
      || app.llm.downloader.isPresent(app.llm.selectedBackend)
      || app.llm.isReady
    let ttsPresent = app.tts.isReady || app.tts.selectedBackend != .phonon31mANE
    let hasKey = app.navigation.apiKeySource != .missing
    let hasHome = app.telemetry.homeDestination != nil
    let hondaSnap = app.honda.snapshot

    let input = SetupReadinessInput(
      micPermission: resolvedMic,
      locationPermission: locationState,
      bluetoothPermission: resolvedBT,
      sttModelPresent: sttPresent,
      llmModelPresent: llmPresent,
      ttsModelPresent: ttsPresent,
      hasGoogleAPIKey: hasKey,
      hasHomeDestination: hasHome,
      hondaConnected: hondaSnap.isConnected || hondaSnap.isReady,
      hondaRegisteredButtons: hondaSnap.registeredButtons,
      hasSavedOBD2Adapter: app.telemetry.lastAdapter != nil,
      obd2Connected: app.telemetry.connectedDeviceId != nil,
      bikeProfileName: app.telemetry.activeBikeProfile.name,
      spotifyConnected: app.spotify.isConnected
    )
    return SetupReadiness.evaluate(input)
  }
}

/// Instrument-style 5-step Setup Checklist & Flow.
/// Strictly isolated from `TelemetryDisplayClock` and `MicMeterState` (ADR-005).
struct SetupFlowView: View {
  let app: AppContainer
  @ObservedObject var stt: STTSession
  @ObservedObject var llm: LLMSession
  @ObservedObject var tts: TTSSession
  @ObservedObject var downloader: GGUFDownloader
  @ObservedObject var honda: HondaBTUStore
  @ObservedObject var telemetry: TelemetryStore
  @ObservedObject var navigation: NavigationStore
  @ObservedObject var spotify: SpotifyStore

  @StateObject private var permissions = SetupPermissionsObserver()
  @AppStorage(SetupReadiness.onboardingDismissedVersionKey) private var dismissedVersion: Int = 0
  @AppStorage(TelemetryStore.autoRecordRideKey) private var autoRecordRideCSV: Bool = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.scenePhase) private var scenePhase

  @State private var currentStep: SetupStepID = .permissions
  @State private var apiKeyDraft: String = ""
  @State private var isTestingAPIKey = false
  @State private var apiKeyTestResult: String?
  @State private var apiKeyTestFailed = false
  @State private var homeSearchQuery: String = ""
  @State private var isSavingHome = false
  @State private var homeError: String?
  @State private var showBikeProfileSheet = false
  @State private var showOBD2ScanSheet = false

  private var theme: AppTheme { AppTheme.make(for: colorScheme) }

  private var readiness: SetupReadiness {
    let locationState = SetupPermissionsObserver.currentLocationState(navigation.locationAuthStatus)
    let sttPresent = stt.cachedModels.contains(stt.selectedModel) || stt.isReadyForMic
    let llmPresent = !llm.selectedBackend.requiresDownload
      || downloader.isPresent(llm.selectedBackend)
      || llm.isReady
    let ttsPresent = tts.isReady || tts.selectedBackend != .phonon31mANE
    let input = SetupReadinessInput(
      micPermission: permissions.micState,
      locationPermission: locationState,
      bluetoothPermission: permissions.bluetoothState,
      sttModelPresent: sttPresent,
      llmModelPresent: llmPresent,
      ttsModelPresent: ttsPresent,
      hasGoogleAPIKey: navigation.apiKeySource != .missing,
      hasHomeDestination: telemetry.homeDestination != nil,
      hondaConnected: honda.snapshot.isConnected || honda.snapshot.isReady,
      hondaRegisteredButtons: honda.snapshot.registeredButtons,
      hasSavedOBD2Adapter: telemetry.lastAdapter != nil,
      obd2Connected: telemetry.connectedDeviceId != nil,
      bikeProfileName: telemetry.activeBikeProfile.name,
      spotifyConnected: spotify.isConnected
    )
    return SetupReadiness.evaluate(input)
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        stepStrip(readiness: readiness)
          .padding(.horizontal, 12)
          .padding(.vertical, 10)
          .background(theme.surface)

        Divider().overlay(theme.border)

        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            switch currentStep {
            case .permissions:
              permissionsStep(readiness: readiness)
            case .voiceModels:
              voiceModelsStep
            case .navAndHome:
              navAndHomeStep
            case .bikeAndBLE:
              bikeAndBLEStep
            case .spotifyAndControls:
              spotifyAndControlsStep
            }
          }
          .padding(16)
        }
        .background(theme.canvasBackground)

        Divider().overlay(theme.border)

        footerBar
          .padding(.horizontal, 16)
          .padding(.vertical, 10)
          .background(theme.surface)
      }
      .navigationTitle("Setup (\(currentStep.stepNumber)/5)")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Close") {
            markDismissedAndClose()
          }
        }
      }
      .onAppear {
        permissions.refresh()
        app.refreshAssetStatus()
        navigation.refreshAPIKeyStatus()
      }
      .onChange(of: scenePhase) { _, phase in
        if phase == .active {
          permissions.refresh()
          navigation.refreshAPIKeyStatus()
        }
      }
      .sheet(isPresented: $showBikeProfileSheet) {
        BikeProfileEditorSheet(telemetry: telemetry)
          .applyAppAppearance()
      }
      .sheet(isPresented: $showOBD2ScanSheet) {
        OBD2ScanSheet(telemetry: telemetry)
          .applyAppAppearance()
      }
    }
  }

  // MARK: - Top Instrument Step Strip

  private func stepStrip(readiness: SetupReadiness) -> some View {
    HStack(spacing: 6) {
      ForEach(SetupStepID.allCases) { step in
        let status = readiness.status(for: step)
        let isSelected = step == currentStep
        let dotColor = statusColor(status)
        Button {
          currentStep = step
        } label: {
          VStack(spacing: 3) {
            HStack(spacing: 3) {
              Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
              Text("\(step.stepNumber)")
                .font(.caption2.bold().monospacedDigit())
                .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
            }
            Text(step.shortTitle)
              .font(.caption2.weight(isSelected ? .bold : .regular))
              .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 6)
          .background(
            isSelected ? theme.accentBlue.opacity(0.14) : theme.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 8)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 8)
              .stroke(isSelected ? theme.accentBlue : theme.border, lineWidth: isSelected ? 1 : 0.75)
          )
        }
        .buttonStyle(.plain)
      }
    }
  }

  private func statusColor(_ status: SetupStepStatus) -> Color {
    switch status {
    case .ready: return theme.success
    case .incomplete: return theme.warning
    case .optional: return theme.textTertiary
    }
  }

  // MARK: - Step 1: Permissions

  private func permissionsStep(readiness: SetupReadiness) -> some View {
    let locationState = SetupPermissionsObserver.currentLocationState(navigation.locationAuthStatus)
    return VStack(alignment: .leading, spacing: 12) {
      stepHeader(
        title: "Permissions",
        subtitle: "Grant Mic, Location, and Bluetooth sequentially. Live status updates immediately.",
        status: readiness.permissionsStatus
      )

      permissionCard(
        icon: "mic.fill",
        title: "Microphone",
        detail: "Required for voice questions and ENT on-demand listening.",
        state: permissions.micState,
        actionLabel: permissions.micState == .notDetermined ? "Allow Mic" : "Granted",
        actionDisabled: permissions.micState.isAuthorizedForCoreUse,
        action: {
          Task { await permissions.requestMic() }
        }
      )

      permissionCard(
        icon: "location.fill",
        title: "Location",
        detail: "Always is recommended for background turn-by-turn cues. GPS updates remain auth-guarded.",
        state: locationState,
        actionLabel: locationButtonLabel(locationState),
        actionDisabled: locationState == .always || locationState.needsSettingsDeepLink,
        action: {
          navigation.requestLocationPermission()
        }
      )

      permissionCard(
        icon: "antenna.radiowaves.left.and.right",
        title: "Bluetooth",
        detail: "Required for Honda CB350RS handlebar switch and ELM327 OBD2 telemetry.",
        state: permissions.bluetoothState,
        actionLabel: permissions.bluetoothState == .notDetermined ? "Allow Bluetooth" : permissions.bluetoothState.badgeLabel,
        actionDisabled: permissions.bluetoothState.isAuthorizedForCoreUse || permissions.bluetoothState.needsSettingsDeepLink,
        action: {
          permissions.requestBluetoothIfNeeded()
        }
      )

      if permissions.micState.needsSettingsDeepLink
        || locationState.needsSettingsDeepLink
        || permissions.bluetoothState.needsSettingsDeepLink
      {
        Button {
          SetupPermissionsObserver.openAppSettings()
        } label: {
          Label("Open iOS Settings", systemImage: "gear")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 10))
      }
    }
  }

  private func locationButtonLabel(_ state: SetupPermissionState) -> String {
    switch state {
    case .notDetermined: return "Allow Location"
    case .whenInUse: return "Upgrade to Always"
    case .always: return "Always OK"
    default: return state.badgeLabel
    }
  }

  private func permissionCard(
    icon: String,
    title: String,
    detail: String,
    state: SetupPermissionState,
    actionLabel: String,
    actionDisabled: Bool,
    action: @escaping () -> Void
  ) -> some View {
    card {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: icon)
          .foregroundStyle(state.isAuthorizedForCoreUse ? theme.success : theme.accentBlue)
          .frame(width: 22)
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(title)
              .font(.subheadline.bold())
              .foregroundStyle(theme.textPrimary)
            Spacer()
            badge(
              state.badgeLabel,
              color: state.isAuthorizedForCoreUse
                ? theme.success
                : (state.needsSettingsDeepLink ? theme.danger : theme.warning)
            )
          }
          Text(detail)
            .font(.caption)
            .foregroundStyle(theme.textSecondary)
          HStack(spacing: 8) {
            Button(actionLabel, action: action)
              .font(.caption.weight(.semibold))
              .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
              .disabled(actionDisabled)
            if state.needsSettingsDeepLink {
              Button("Settings") {
                SetupPermissionsObserver.openAppSettings()
              }
              .font(.caption.weight(.semibold))
              .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
            }
          }
          .padding(.top, 2)
        }
      }
    }
  }

  // MARK: - Step 2: Voice Models

  private var voiceModelsStep: some View {
    let sttPresent = stt.cachedModels.contains(stt.selectedModel) || stt.isReadyForMic
    let llmPresent = !llm.selectedBackend.requiresDownload
      || downloader.isPresent(llm.selectedBackend)
      || llm.isReady
    let ttsPresent = tts.isReady || tts.selectedBackend != .phonon31mANE

    return VStack(alignment: .leading, spacing: 12) {
      stepHeader(
        title: "Voice Models",
        subtitle: "Download on-device models once for offline STT, LLM reasoning, and ANE TTS.",
        status: readiness.voiceModelsStatus
      )

      modelRow(
        name: "Moonshine small-streaming-en",
        role: "Speech-to-Text (1T ORT)",
        ready: sttPresent,
        progress: stt.downloadProgress,
        isLoading: stt.isLoading,
        detail: stt.isReadyForMic ? "Loaded" : (sttPresent ? "Cached" : stt.status)
      )

      modelRow(
        name: "LFM3-1.7B-QAD-Q4_0",
        role: "On-Device LLM (llama.cpp)",
        ready: llmPresent,
        progress: downloader.isDownloading ? downloader.progress : nil,
        isLoading: llm.isLoading || downloader.isDownloading,
        detail: llm.isReady ? "Loaded" : (llmPresent ? "Downloaded" : (downloader.statusMessage.isEmpty ? llm.selectedBackend.sizeLabel : downloader.statusMessage))
      )

      modelRow(
        name: "Phonon 31m",
        role: "Text-to-Speech (ANE fp16Fused)",
        ready: ttsPresent,
        progress: tts.downloadProgress,
        isLoading: tts.isLoading,
        detail: tts.isReady ? "Loaded" : tts.status
      )

      if let err = app.prepareError, !err.isEmpty {
        Text(err)
          .font(.caption)
          .foregroundStyle(theme.danger)
      }

      HStack(spacing: 8) {
        if downloader.isDownloading {
          Button("Cancel Download", role: .cancel) {
            downloader.cancel()
          }
          .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 10))
        } else {
          Button {
            Task { await app.downloadAndPrepareAll() }
          } label: {
            Label(app.isPreparingStack ? "Downloading…" : "Download All", systemImage: "arrow.down.circle.fill")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 10))
          .disabled(app.isAnyLoading)
        }
      }

      Button("Skip (Nav/Telemetry Only)") {
        advanceStep()
      }
      .font(.caption.weight(.semibold))
      .frame(maxWidth: .infinity)
      .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 10))
    }
  }

  private func modelRow(
    name: String,
    role: String,
    ready: Bool,
    progress: Double?,
    isLoading: Bool,
    detail: String
  ) -> some View {
    card {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          VStack(alignment: .leading, spacing: 1) {
            Text(name)
              .font(.subheadline.bold())
              .foregroundStyle(theme.textPrimary)
            Text(role)
              .font(.caption2)
              .foregroundStyle(theme.textSecondary)
          }
          Spacer()
          badge(ready ? "Ready" : (isLoading ? "Working" : "Missing"), color: ready ? theme.success : (isLoading ? theme.accentBlue : theme.warning))
        }
        if let progress, progress > 0, progress < 1 {
          ProgressView(value: progress)
            .tint(theme.accentBlue)
        } else if isLoading && !ready {
          ProgressView()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if !detail.isEmpty {
          Text(detail)
            .font(.caption2)
            .foregroundStyle(theme.textTertiary)
            .lineLimit(2)
        }
      }
    }
  }

  // MARK: - Step 3: Nav & Home

  private var navAndHomeStep: some View {
    let bundleID = Bundle.main.bundleIdentifier ?? "com.ankit.motocue"
    return VStack(alignment: .leading, spacing: 12) {
      stepHeader(
        title: "Nav & Home",
        subtitle: "Configure your Google API key in Keychain and optionally save a Home destination.",
        status: readiness.navAndHomeStatus
      )

      card {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Google API Key")
              .font(.subheadline.bold())
              .foregroundStyle(theme.textPrimary)
            Spacer()
            badge(
              navigation.apiKeySource == .missing ? "Missing" : "Saved (\(navigation.apiKeySource.rawValue))",
              color: navigation.apiKeySource == .missing ? theme.warning : theme.success
            )
          }

          Text("Bundle ID: \(bundleID)\nEnable: Routes API + Places API (New)")
            .font(.caption.monospaced())
            .foregroundStyle(theme.textSecondary)

          SecureField("Paste Google Maps API key", text: $apiKeyDraft)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textFieldStyle(.roundedBorder)

          HStack(spacing: 8) {
            Button("Save Key") {
              let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
              guard !trimmed.isEmpty else { return }
              navigation.saveAPIKeyToKeychain(trimmed)
              apiKeyDraft = ""
              apiKeyTestResult = nil
            }
            .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
            .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button(isTestingAPIKey ? "Testing…" : "Test Key") {
              Task { await runKeyTest() }
            }
            .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
            .disabled(isTestingAPIKey || (navigation.apiKeySource == .missing && apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
          }

          if let result = apiKeyTestResult {
            Text(result)
              .font(.caption)
              .foregroundStyle(apiKeyTestFailed ? theme.danger : theme.success)
          }
        }
      }

      card {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Set Home")
              .font(.subheadline.bold())
              .foregroundStyle(theme.textPrimary)
            Spacer()
            badge(telemetry.homeDestination != nil ? "Saved" : "Optional", color: telemetry.homeDestination != nil ? theme.success : theme.textTertiary)
          }

          if let home = telemetry.homeDestination {
            HStack {
              VStack(alignment: .leading, spacing: 2) {
                Text(home.name)
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(theme.textPrimary)
                if let addr = home.address, !addr.isEmpty {
                  Text(addr)
                    .font(.caption)
                    .foregroundStyle(theme.textSecondary)
                }
              }
              Spacer()
              Button("Clear", role: .destructive) {
                telemetry.setHomeDestination(nil)
              }
              .font(.caption.weight(.semibold))
              .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
            }
          } else {
            Text("Say \"navigate home\" or \"destination as home\" once saved.")
              .font(.caption)
              .foregroundStyle(theme.textSecondary)
          }

          TextField("Search home address (Places IN)", text: $homeSearchQuery)
            .textFieldStyle(.roundedBorder)
            .onChange(of: homeSearchQuery) { _, query in
              homeError = nil
              navigation.searchPlaces(query: query)
            }

          if navigation.isSearchingPlaces || isSavingHome {
            ProgressView()
              .frame(maxWidth: .infinity, alignment: .leading)
          }

          if let err = homeError ?? navigation.placeSearchError {
            Text(err)
              .font(.caption)
              .foregroundStyle(theme.danger)
          }

          ForEach(navigation.placeSuggestions.prefix(5)) { suggestion in
            Button {
              Task { await selectHomeSuggestion(suggestion) }
            } label: {
              VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.primaryText)
                  .font(.caption.bold())
                  .foregroundStyle(theme.textPrimary)
                if !suggestion.secondaryText.isEmpty {
                  Text(suggestion.secondaryText)
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            Divider().overlay(theme.border.opacity(0.6))
          }
        }
      }
    }
  }

  private func runKeyTest() async {
    isTestingAPIKey = true
    apiKeyTestResult = nil
    apiKeyTestFailed = false
    defer { isTestingAPIKey = false }
    let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    let result = await navigation.testAPIKey(trimmed.isEmpty ? nil : trimmed)
    switch result {
    case .success(let msg):
      apiKeyTestResult = msg
      apiKeyTestFailed = false
    case .failure(let err):
      apiKeyTestResult = err.localizedDescription
      apiKeyTestFailed = true
    }
  }

  private func selectHomeSuggestion(_ suggestion: PlaceAutocompleteSuggestion) async {
    isSavingHome = true
    homeError = nil
    defer { isSavingHome = false }
    let result = await navigation.resolvePlaceForHome(suggestion)
    switch result {
    case .success(let dest):
      telemetry.setHomeDestination(dest)
      homeSearchQuery = ""
    case .failure(let err):
      homeError = err.localizedDescription
    }
  }

  // MARK: - Step 4: Bike & BLE

  private var bikeAndBLEStep: some View {
    let profile = telemetry.activeBikeProfile
    return VStack(alignment: .leading, spacing: 12) {
      stepHeader(
        title: "Bike & BLE",
        subtitle: "Configure your bike profile, Honda handlebar switch, and ELM327 OBD2 adapter.",
        status: readiness.bikeAndBLEStatus
      )

      card {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Bike Profile")
              .font(.subheadline.bold())
              .foregroundStyle(theme.textPrimary)
            Spacer()
            badge(profile.name, color: theme.accentBlue)
          }
          Text(String(format: "Tank %.1f L · Reserve %.1f L · %@", profile.tankCapacityL, profile.reserveL, profile.coolingType.rawValue))
            .font(.caption)
            .foregroundStyle(theme.textSecondary)
          Button("Edit Bike Profile & Ranges") {
            showBikeProfileSheet = true
          }
          .font(.caption.weight(.semibold))
          .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
        }
      }

      card {
        VStack(alignment: .leading, spacing: 8) {
          Toggle(isOn: Binding(
            get: { honda.snapshot.enabled },
            set: { honda.setEnabled($0) }
          )) {
            VStack(alignment: .leading, spacing: 1) {
              Text("Honda CB350RS BTU")
                .font(.subheadline.bold())
                .foregroundStyle(theme.textPrimary)
              Text(honda.snapshot.state)
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
            }
          }

          HStack(spacing: 6) {
            ForEach([HondaButton.ent, .up, .down, .back], id: \.rawValue) { button in
              let registered = honda.snapshot.registeredButtons.contains(button)
              badge(
                button.label,
                color: registered ? theme.success : theme.textTertiary
              )
            }
          }

          if honda.snapshot.canRequestMode && !honda.snapshot.isReady {
            Button("Request Phone Mode") {
              honda.requestPhoneMode()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
          }
        }
      }

      card {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            VStack(alignment: .leading, spacing: 1) {
              Text("ELM327 OBD2 Adapter")
                .font(.subheadline.bold())
                .foregroundStyle(theme.textPrimary)
              Text(telemetry.connectedDeviceName ?? telemetry.lastAdapter?.name ?? "None selected")
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
            }
            Spacer()
            badge(
              telemetry.connectedDeviceId != nil ? "Connected" : (telemetry.lastAdapter != nil ? "Saved" : "Unset"),
              color: telemetry.connectedDeviceId != nil ? theme.success : (telemetry.lastAdapter != nil ? theme.accentBlue : theme.textTertiary)
            )
          }

          Button("Pick OBD2 Adapter") {
            showOBD2ScanSheet = true
          }
          .font(.caption.weight(.semibold))
          .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))

          Toggle(isOn: $autoRecordRideCSV) {
            VStack(alignment: .leading, spacing: 1) {
              Text("Auto-Record Ride CSV")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
              Text("Starts on real OBD2 polling; ignores Mock OBD2.")
                .font(.caption2)
                .foregroundStyle(theme.textSecondary)
            }
          }
        }
      }

      Button("Not Near Bike — Skip (Desk/Mock Mode)") {
        advanceStep()
      }
      .font(.caption.weight(.semibold))
      .frame(maxWidth: .infinity)
      .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 10))
    }
  }

  // MARK: - Step 5: Spotify & Controls

  private var spotifyAndControlsStep: some View {
    VStack(alignment: .leading, spacing: 12) {
      stepHeader(
        title: "Spotify & Controls",
        subtitle: "Optional Spotify PKCE connection and handlebar button reference.",
        status: readiness.spotifyAndControlsStatus
      )

      card {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Spotify (Optional)")
              .font(.subheadline.bold())
              .foregroundStyle(theme.textPrimary)
            Spacer()
            badge(spotify.isConnected ? "Connected" : "Optional", color: spotify.isConnected ? theme.success : theme.textTertiary)
          }

          TextField("Spotify Client ID", text: $spotify.clientID)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .textFieldStyle(.roundedBorder)

          Text("Requires playlist scopes in your Spotify app dashboard. Start Spotify once on iPhone before riding so an active device is ready.")
            .font(.caption2)
            .foregroundStyle(theme.textSecondary)

          HStack(spacing: 8) {
            if spotify.isConnected {
              Button("Disconnect", role: .destructive) {
                spotify.disconnect()
              }
              .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
            } else {
              Button(spotify.isAuthenticating ? "Connecting…" : "Connect Spotify") {
                Task { await spotify.connect() }
              }
              .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
              .disabled(spotify.isAuthenticating || spotify.clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Spacer()
            Text(spotify.statusMessage)
              .font(.caption2)
              .foregroundStyle(theme.textSecondary)
              .lineLimit(1)
          }
        }
      }

      card {
        VStack(alignment: .leading, spacing: 8) {
          Text("Handlebar Controls Legend")
            .font(.subheadline.bold())
            .foregroundStyle(theme.textPrimary)
          legendRow("ENT", "Accept alt route · or Ask / Cancel voice turn")
          legendRow("UP", "Spotify next track")
          legendRow("DOWN", "Spotify previous track")
          legendRow("BACK", "Cancel turn → dismiss cue → next turn (if nav) / play-pause")
        }
      }

      Button {
        markDismissedAndClose()
      } label: {
        Label("Done — Go to Ride", systemImage: "checkmark.circle.fill")
          .frame(maxWidth: .infinity, minHeight: 44)
      }
      .buttonStyle(CrispProminentButtonStyle(tint: theme.success, compact: true, cornerRadius: 10))
    }
  }

  private func legendRow(_ button: String, _ desc: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text(button)
        .font(.caption.bold().monospaced())
        .foregroundStyle(theme.textPrimary)
        .frame(width: 52, alignment: .leading)
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 6))
      Text(desc)
        .font(.caption)
        .foregroundStyle(theme.textSecondary)
      Spacer(minLength: 0)
    }
  }

  // MARK: - Footer Navigation

  private var footerBar: some View {
    HStack(spacing: 10) {
      Button("Back") {
        goBackStep()
      }
      .buttonStyle(CrispBorderedButtonStyle(compact: true, cornerRadius: 8))
      .disabled(currentStep == .permissions)

      Spacer()

      if currentStep != .spotifyAndControls {
        Button("Skip") {
          advanceStep()
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(theme.textSecondary)

        Button("Next") {
          advanceStep()
        }
        .buttonStyle(CrispProminentButtonStyle(compact: true, cornerRadius: 8))
      } else {
        Button("Done") {
          markDismissedAndClose()
        }
        .buttonStyle(CrispProminentButtonStyle(tint: theme.success, compact: true, cornerRadius: 8))
      }
    }
  }

  private func advanceStep() {
    let all = SetupStepID.allCases
    guard let idx = all.firstIndex(of: currentStep), idx + 1 < all.count else { return }
    currentStep = all[idx + 1]
  }

  private func goBackStep() {
    let all = SetupStepID.allCases
    guard let idx = all.firstIndex(of: currentStep), idx > 0 else { return }
    currentStep = all[idx - 1]
  }

  private func markDismissedAndClose() {
    dismissedVersion = SetupReadiness.currentOnboardingVersion
    dismiss()
  }

  // MARK: - Shared UI Primitives

  private func stepHeader(title: String, subtitle: String, status: SetupStepStatus) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(title)
          .font(.title3.bold())
          .foregroundStyle(theme.textPrimary)
        Spacer()
        badge(status.label, color: statusColor(status))
      }
      Text(subtitle)
        .font(.caption)
        .foregroundStyle(theme.textSecondary)
    }
  }

  private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    content()
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(12)
      .background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 0.75))
  }

  private func badge(_ text: String, color: Color) -> some View {
    Text(text)
      .font(.caption2.bold())
      .foregroundStyle(color)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(color.opacity(0.14), in: Capsule())
      .lineLimit(1)
  }
}
