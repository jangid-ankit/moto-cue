import Foundation

enum SetupStepID: String, CaseIterable, Identifiable, Sendable {
  case permissions
  case voiceModels
  case navAndHome
  case bikeAndBLE
  case spotifyAndControls

  var id: String { rawValue }

  var stepNumber: Int {
    switch self {
    case .permissions: return 1
    case .voiceModels: return 2
    case .navAndHome: return 3
    case .bikeAndBLE: return 4
    case .spotifyAndControls: return 5
    }
  }

  var title: String {
    switch self {
    case .permissions: return "Permissions"
    case .voiceModels: return "Voice Models"
    case .navAndHome: return "Nav & Home"
    case .bikeAndBLE: return "Bike & BLE"
    case .spotifyAndControls: return "Spotify & Controls"
    }
  }

  var shortTitle: String {
    switch self {
    case .permissions: return "Perms"
    case .voiceModels: return "Models"
    case .navAndHome: return "Nav"
    case .bikeAndBLE: return "Bike"
    case .spotifyAndControls: return "Spotify"
    }
  }
}

enum SetupStepStatus: String, Equatable, Sendable {
  case ready
  case incomplete
  case optional

  var label: String {
    switch self {
    case .ready: return "Ready"
    case .incomplete: return "Incomplete"
    case .optional: return "Optional"
    }
  }
}

enum SetupPermissionState: String, Equatable, Sendable {
  case notDetermined
  case whenInUse
  case always
  case granted
  case denied
  case restricted
  case poweredOff

  var isAuthorizedForCoreUse: Bool {
    switch self {
    case .always, .whenInUse, .granted:
      return true
    case .notDetermined, .denied, .restricted, .poweredOff:
      return false
    }
  }

  var needsSettingsDeepLink: Bool {
    self == .denied || self == .restricted
  }

  var badgeLabel: String {
    switch self {
    case .notDetermined: return "Not Set"
    case .whenInUse: return "When In Use"
    case .always: return "Always"
    case .granted: return "Granted"
    case .denied: return "Denied"
    case .restricted: return "Restricted"
    case .poweredOff: return "BT Off"
    }
  }
}

struct SetupReadinessInput: Equatable, Sendable {
  var micPermission: SetupPermissionState
  var locationPermission: SetupPermissionState
  var bluetoothPermission: SetupPermissionState
  var sttModelPresent: Bool
  var llmModelPresent: Bool
  var ttsModelPresent: Bool
  var hasGoogleAPIKey: Bool
  var hasHomeDestination: Bool
  var hondaConnected: Bool
  var hondaRegisteredButtons: Set<HondaButton>
  var hasSavedOBD2Adapter: Bool
  var obd2Connected: Bool
  var bikeProfileName: String
  var spotifyConnected: Bool
}

struct SetupStepSummary: Equatable, Identifiable, Sendable {
  let id: SetupStepID
  let status: SetupStepStatus
  let detail: String
}

/// Pure-Swift readiness model computed strictly from live snapshot inputs.
/// Never duplicates or persists OS permission or Keychain flags; only
/// `onboardingDismissedVersionKey` (`Int`) is stored in `UserDefaults`.
struct SetupReadiness: Equatable, Sendable {
  static let currentOnboardingVersion: Int = 1
  static let onboardingDismissedVersionKey: String = "ui.onboardingDismissedVersion"

  let permissionsStatus: SetupStepStatus
  let voiceModelsStatus: SetupStepStatus
  let navAndHomeStatus: SetupStepStatus
  let bikeAndBLEStatus: SetupStepStatus
  let spotifyAndControlsStatus: SetupStepStatus
  let steps: [SetupStepSummary]

  var hasMissingCoreSetup: Bool {
    permissionsStatus == .incomplete
      || voiceModelsStatus == .incomplete
      || navAndHomeStatus == .incomplete
  }

  var hasIncompleteOptionalSetup: Bool {
    navAndHomeStatus == .optional
      || bikeAndBLEStatus != .ready
      || spotifyAndControlsStatus != .ready
  }

  /// True when any core or optional item is not yet `.ready` (drives the LeanRideView pill).
  var hasAnyIncomplete: Bool {
    steps.contains { $0.status != .ready }
  }

  var incompleteCount: Int {
    steps.filter { $0.status != .ready }.count
  }

  func status(for step: SetupStepID) -> SetupStepStatus {
    switch step {
    case .permissions: return permissionsStatus
    case .voiceModels: return voiceModelsStatus
    case .navAndHome: return navAndHomeStatus
    case .bikeAndBLE: return bikeAndBLEStatus
    case .spotifyAndControls: return spotifyAndControlsStatus
    }
  }

  static func evaluate(_ input: SetupReadinessInput) -> SetupReadiness {
    // 1. Permissions (Mic, Location, Bluetooth)
    let permissionsReady = input.micPermission.isAuthorizedForCoreUse
      && input.locationPermission.isAuthorizedForCoreUse
      && input.bluetoothPermission.isAuthorizedForCoreUse
    let permissionsStatus: SetupStepStatus = permissionsReady ? .ready : .incomplete
    let permissionsDetail: String
    if permissionsReady {
      permissionsDetail = input.locationPermission == .always
        ? "Mic, Always Location, Bluetooth"
        : "Granted (Always Location recommended)"
    } else {
      var missing: [String] = []
      if !input.micPermission.isAuthorizedForCoreUse { missing.append("Mic") }
      if !input.locationPermission.isAuthorizedForCoreUse { missing.append("Location") }
      if !input.bluetoothPermission.isAuthorizedForCoreUse { missing.append("Bluetooth") }
      permissionsDetail = "Needs \(missing.joined(separator: ", "))"
    }

    // 2. Voice Models (Moonshine STT, LFM3 LLM, Phonon TTS)
    let voiceModelsReady = input.sttModelPresent && input.llmModelPresent && input.ttsModelPresent
    let voiceModelsStatus: SetupStepStatus = voiceModelsReady ? .ready : .incomplete
    let voiceModelsDetail: String
    if voiceModelsReady {
      voiceModelsDetail = "STT, LLM, and TTS ready"
    } else {
      var missing: [String] = []
      if !input.sttModelPresent { missing.append("Moonshine") }
      if !input.llmModelPresent { missing.append("LFM3") }
      if !input.ttsModelPresent { missing.append("Phonon") }
      voiceModelsDetail = "Missing \(missing.joined(separator: ", "))"
    }

    // 3. Nav & Home (Google API key is core; saved Home is optional enhancement)
    let navAndHomeStatus: SetupStepStatus
    let navAndHomeDetail: String
    if !input.hasGoogleAPIKey {
      navAndHomeStatus = .incomplete
      navAndHomeDetail = "Google API key missing"
    } else if !input.hasHomeDestination {
      navAndHomeStatus = .optional
      navAndHomeDetail = "Key saved · Home not set"
    } else {
      navAndHomeStatus = .ready
      navAndHomeDetail = "Key & Home configured"
    }

    // 4. Bike & BLE (Honda BTU + OBD2 are optional for desk/mock mode)
    let hasOBD = input.obd2Connected || input.hasSavedOBD2Adapter
    let bikeAndBLEStatus: SetupStepStatus = (input.hondaConnected && hasOBD) ? .ready : .optional
    let bikeParts: [String] = [
      input.bikeProfileName,
      input.hondaConnected ? "BTU (\(input.hondaRegisteredButtons.count)/4)" : "BTU off",
      input.obd2Connected ? "OBD2 live" : (input.hasSavedOBD2Adapter ? "OBD2 saved" : "OBD2 unset"),
    ]
    let bikeAndBLEDetail = bikeParts.joined(separator: " · ")

    // 5. Spotify & Controls (optional)
    let spotifyAndControlsStatus: SetupStepStatus = input.spotifyConnected ? .ready : .optional
    let spotifyAndControlsDetail = input.spotifyConnected
      ? "Spotify connected"
      : "Optional Spotify + button guide"

    let steps: [SetupStepSummary] = [
      SetupStepSummary(id: .permissions, status: permissionsStatus, detail: permissionsDetail),
      SetupStepSummary(id: .voiceModels, status: voiceModelsStatus, detail: voiceModelsDetail),
      SetupStepSummary(id: .navAndHome, status: navAndHomeStatus, detail: navAndHomeDetail),
      SetupStepSummary(id: .bikeAndBLE, status: bikeAndBLEStatus, detail: bikeAndBLEDetail),
      SetupStepSummary(id: .spotifyAndControls, status: spotifyAndControlsStatus, detail: spotifyAndControlsDetail),
    ]

    return SetupReadiness(
      permissionsStatus: permissionsStatus,
      voiceModelsStatus: voiceModelsStatus,
      navAndHomeStatus: navAndHomeStatus,
      bikeAndBLEStatus: bikeAndBLEStatus,
      spotifyAndControlsStatus: spotifyAndControlsStatus,
      steps: steps
    )
  }

  /// Auto-presentation gate. Must return `false` unless `sceneIsActive == true` so
  /// CoreBluetooth background wakes never present onboarding or trigger model loads.
  static func shouldAutoPresent(
    dismissedVersion: Int,
    currentVersion: Int = currentOnboardingVersion,
    sceneIsActive: Bool,
    hasMissingCoreSetup: Bool
  ) -> Bool {
    guard sceneIsActive else { return false }
    return dismissedVersion < currentVersion && hasMissingCoreSetup
  }
}
