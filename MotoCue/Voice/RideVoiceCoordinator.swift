import AVFoundation
import Foundation
import SwiftUI
import UIKit

enum StackComponentAction: Equatable, Sendable {
  case skip
  case load
}

enum LLMStackLoadAction: Equatable, Sendable {
  case skip
  case switchGpuLayers(Int32)
  case load(Int32)
}

/// Pure selective-loading plan shared by `AppContainer` and `RideVoiceCoordinator`.
struct StackLoadPlan: Equatable, Sendable {
  let stt: StackComponentAction
  let llm: LLMStackLoadAction
  let tts: StackComponentAction

  var needsAnyAction: Bool {
    stt != .skip || llm != .skip || tts != .skip
  }

  static func compute(
    forceReload: Bool,
    sttReady: Bool,
    sttLoadedModel: STTModelOption?,
    sttSelectedModel: STTModelOption,
    sttLoadedSingleThreadORT: Bool,
    sttSingleThreadORT: Bool,
    llmReady: Bool,
    llmLoadedBackend: LLMBackendKind?,
    llmSelectedBackend: LLMBackendKind,
    llmActiveGpuLayers: Int32,
    llmTargetGpuLayers: Int32,
    llmLoadedCpuThreads: Int32?,
    llmCpuThreads: Int32,
    ttsReady: Bool,
    ttsLoadedBackend: TTSBackendKind?,
    ttsSelectedBackend: TTSBackendKind,
    ttsLoadedPhononMimiMode: PhononMimiMode?,
    ttsPhononMimiMode: PhononMimiMode
  ) -> StackLoadPlan {
    let sttAction: StackComponentAction = (
      forceReload
        || !sttReady
        || sttLoadedModel != sttSelectedModel
        || sttLoadedSingleThreadORT != sttSingleThreadORT
    ) ? .load : .skip

    let llmAction: LLMStackLoadAction
    if forceReload
      || !llmReady
      || llmLoadedBackend != llmSelectedBackend
      || (llmSelectedBackend.requiresDownload && llmLoadedCpuThreads != llmCpuThreads)
    {
      llmAction = .load(llmTargetGpuLayers)
    } else if llmSelectedBackend.requiresDownload && llmActiveGpuLayers != llmTargetGpuLayers {
      llmAction = .switchGpuLayers(llmTargetGpuLayers)
    } else {
      llmAction = .skip
    }

    let ttsAction: StackComponentAction = (
      forceReload
        || !ttsReady
        || ttsLoadedBackend != ttsSelectedBackend
        || (ttsSelectedBackend == .phonon31mANE && ttsLoadedPhononMimiMode != ttsPhononMimiMode)
    ) ? .load : .skip

    return StackLoadPlan(stt: sttAction, llm: llmAction, tts: ttsAction)
  }
}

enum BackgroundLLMAction: Equatable, Sendable {
  case none
  case unloadIdle
  case switchToCPU
}

struct MetalSwitchPromptState: Equatable, Sendable {
  let id = UUID()
  let targetGpuLayers: Int32
  let durationSec: TimeInterval
  let expiresAt: Date
}

/// Pure state & compute transition rules so Ride Voice mode behavior can be unit-tested offline.
enum RideVoicePolicy {
  /// Computes the safe runtime `nGpuLayers` given the user's saved preference,
  /// whether Ride Voice is armed, the Auto-Switch setting, and app foreground state.
  static func effectiveGpuLayers(
    savedGpuLayers: Int32,
    isRideArmed: Bool,
    autoSwitchOnBackground: Bool,
    isAppActive: Bool
  ) -> Int32 {
    guard savedGpuLayers > 0 else { return 0 }
    if autoSwitchOnBackground {
      return isAppActive ? savedGpuLayers : 0
    }
    if isRideArmed {
      // Without Auto-Switch, Ride Voice runs CPU-only so locking the phone never crashes Metal.
      return 0
    }
    return isAppActive ? savedGpuLayers : 0
  }

  /// Decides what to do with a GGUF LLM when the device locks or enters real background.
  static func backgroundLLMAction(
    hasOrLoadingGGUF: Bool,
    activeRuntimeGpuLayers: Int32,
    savedGpuLayers: Int32,
    isLoadingOrSwitching: Bool,
    isRideArmed: Bool,
    isMicRecording: Bool,
    autoSwitchOnBackground: Bool
  ) -> BackgroundLLMAction {
    guard hasOrLoadingGGUF else { return .none }
    if isRideArmed || isMicRecording {
      if activeRuntimeGpuLayers != 0 || isLoadingOrSwitching {
        return .switchToCPU
      }
      return .none
    }
    // Always quiesce resident/loading Metal weights when backgrounded, even when Auto-Switch is off,
    // so iOS never triggers Metal background command errors (Error 6).
    if activeRuntimeGpuLayers > 0 || (isLoadingOrSwitching && savedGpuLayers > 0) {
      return .unloadIdle
    }
    return .none
  }

  /// Determines whether unlocking/returning to foreground should display the opt-in Metal prompt.
  static func shouldOfferMetalSwitchOnUnlock(
    autoSwitchOnBackground: Bool,
    savedGpuLayers: Int32,
    hasLoadedGGUF: Bool,
    activeRuntimeGpuLayers: Int32,
    isLoadingOrSwitching: Bool,
    isGenerating: Bool
  ) -> Bool {
    autoSwitchOnBackground
      && savedGpuLayers > 0
      && hasLoadedGGUF
      && activeRuntimeGpuLayers == 0
      && !isLoadingOrSwitching
      && !isGenerating
  }

  /// Determines the next RideVoicePhase when Honda BTU transitions while Ride Voice is armed.
  static func shouldTrackBikeConnection(hondaSnapshot: HondaBTUSnapshot) -> Bool {
    hondaSnapshot.isConnected || hondaSnapshot.isReady
  }

  static func nextPhaseOnHondaTransition(
    currentPhase: RideVoicePhase,
    engineMode: VoiceEngineMode,
    hondaSnapshot: HondaBTUSnapshot,
    bikeWasConnectedInSession: Bool
  ) -> RideVoicePhase {
    guard currentPhase.isArmed else { return .off }

    // If Honda has not actually connected in this session (including enabled-but-absent
    // desk/phone sessions), ignore idle/scanning/disconnected Honda updates.
    if !bikeWasConnectedInSession && !hondaSnapshot.isConnected && !hondaSnapshot.isReady {
      return currentPhase
    }

    if hondaSnapshot.state == "Off" {
      return .off
    }

    // Fatal auth/setup error states contain " · " except transient reconnect / connected notices.
    let isFatalError = hondaSnapshot.state.contains(" · ")
      && !hondaSnapshot.state.hasPrefix("Disconnected")
      && !hondaSnapshot.state.hasPrefix("Connected")
    if isFatalError {
      return .off
    }

    if hondaSnapshot.isReady {
      if currentPhase == .waitingBikeReconnect {
        return engineMode == .alwaysOnGated ? .listeningGated : .entReady
      }
      return currentPhase
    }

    // Transient disconnect, brownout reconnect, or mode flip back to bike mode (0x0A).
    return .waitingBikeReconnect
  }
}

/// Unified orchestrator tying Honda BTU ENT control, OBD2 telemetry, Audio Mode switching
/// (Always-On Gated vs ENT On-Demand / CallKit HFP), and Auto-Switch Metal <-> CPU together.
@MainActor
final class RideVoiceCoordinator: ObservableObject {
  @Published var audioEngineMode: VoiceEngineMode = .alwaysOnGated {
    didSet {
      UserDefaults.standard.set(audioEngineMode.rawValue, forKey: Self.keyAudioEngineMode)
    }
  }
  @Published var onDemandAudioPolicy: VoiceAudioMode = .automatic {
    didSet {
      UserDefaults.standard.set(onDemandAudioPolicy.rawValue, forKey: Self.keyOnDemandPolicy)
      sessionCoordinator.configure(mode: onDemandAudioPolicy, useA2DPForDockedTTS: useA2DPForDockedTTS)
    }
  }
  @Published var useA2DPForDockedTTS: Bool = true {
    didSet {
      UserDefaults.standard.set(useA2DPForDockedTTS, forKey: Self.keyUseA2DP)
      sessionCoordinator.configure(mode: onDemandAudioPolicy, useA2DPForDockedTTS: useA2DPForDockedTTS)
    }
  }
  @Published var autoSwitchComputeOnBackground: Bool = true {
    didSet {
      UserDefaults.standard.set(autoSwitchComputeOnBackground, forKey: Self.keyAutoSwitchCompute)
      if !autoSwitchComputeOnBackground {
        dismissMetalSwitchPrompt()
        Task { await syncComputeForCurrentLifecycle(reason: "Auto-Switch toggled") }
      } else if UIApplication.shared.applicationState == .active {
        maybePresentMetalSwitchPrompt()
      }
    }
  }
  @Published var followUpWindowEnabled: Bool = true {
    didSet {
      UserDefaults.standard.set(followUpWindowEnabled, forKey: Self.keyFollowUpWindow)
    }
  }

  @Published private(set) var ridePhase: RideVoicePhase = .off
  @Published private(set) var statusBanner: String = "Ready"
  @Published private(set) var activePipeline: ResolvedAudioPipeline?
  @Published private(set) var coordinatorState: VoiceSessionState = .idle
  @Published private(set) var metalSwitchPrompt: MetalSwitchPromptState?

  var isRideVoiceArmed: Bool { ridePhase.isArmed }

  let stt: STTSession
  let llm: LLMSession
  let tts: TTSSession
  let honda: HondaBTUStore
  let telemetry: TelemetryStore
  let navigation: NavigationStore?

  private let sessionCoordinator = VoiceSessionCoordinator.shared
  private weak var rideLogger: RideSessionLogger?

  func attachRideLogger(_ logger: RideSessionLogger) {
    rideLogger = logger
  }
  private var bikeWasConnectedInSession = false
  private var onDemandTurnTask: Task<Void, Never>?
  private var onDemandTurnID: UUID?
  private var alwaysOnTurnTask: Task<Void, Never>?
  private var alwaysOnTurnID: UUID?
  private var activeListenID: UUID?
  private var activeNavCueTask: Task<Void, Never>?
  private var activeNavCueToken: UUID?
  private var activeNavCuePriority: Int?
  private var activeNavCueStream: (any TTSLiveStream)?
  private var activeNavCueDidMuteMic: Bool = false
  private var activeNavCueActivatedPlayback: Bool = false
  private var activeNavCueAdoptedCoordinator: Bool = false
  private var activeNavCueDuplexActive: Bool = false
  private var activeNavCueWasMuted: Bool = false
  private var activeNavCueDidInterruptAssistant: Bool = false
  private var lastLoggedHondaState: String?
  private let navSessionQueue = DispatchQueue(label: "MotoCue.NavTTS.session", qos: .userInitiated)
  private var noSpeechTimer: Task<Void, Never>?
  private var maxSpeechTimer: Task<Void, Never>?
  private var activeLineContinuation: CheckedContinuation<CompletedLineRecord?, Never>?
  private var observers: [NSObjectProtocol] = []
  private var engineWatchTimer: Timer?
  private var metalPromptDismissTask: Task<Void, Never>?
  private var isInBackground = false

  private static let keyAudioEngineMode = "ntq.voice.audioEngineMode"
  private static let keyOnDemandPolicy = "ntq.voice.onDemandPolicy"
  private static let keyUseA2DP = "ntq.voice.useA2DPForDockedTTS"
  private static let keyAutoSwitchCompute = "ntq.voice.autoSwitchComputeOnBG"
  private static let keyFollowUpWindow = "ntq.voice.followUpWindowEnabled"
  private static let noSpeechTimeoutSeconds: Double = 8.0
  private static let followUpAcousticTailNs: UInt64 = 250_000_000
  private static let maxSpeechTimeoutSeconds: Double = 25.0
  static let maxFollowUpTurns: Int = 10
  static let metalSwitchPromptDurationSec: TimeInterval = 5.0

  init(
    stt: STTSession,
    llm: LLMSession,
    tts: TTSSession,
    honda: HondaBTUStore,
    telemetry: TelemetryStore,
    navigation: NavigationStore? = nil
  ) {
    self.stt = stt
    self.llm = llm
    self.tts = tts
    self.honda = honda
    self.telemetry = telemetry
    self.navigation = navigation

    let d = UserDefaults.standard
    if let rawMode = d.string(forKey: Self.keyAudioEngineMode),
       let parsed = VoiceEngineMode(rawValue: rawMode)
    {
      audioEngineMode = parsed
    }
    if let rawPolicy = d.string(forKey: Self.keyOnDemandPolicy),
       let parsed = VoiceAudioMode(rawValue: rawPolicy)
    {
      onDemandAudioPolicy = parsed
    }
    if d.object(forKey: Self.keyUseA2DP) != nil {
      useA2DPForDockedTTS = d.bool(forKey: Self.keyUseA2DP)
    }
    if d.object(forKey: Self.keyAutoSwitchCompute) != nil {
      autoSwitchComputeOnBackground = d.bool(forKey: Self.keyAutoSwitchCompute)
    }
    if d.object(forKey: Self.keyFollowUpWindow) != nil {
      followUpWindowEnabled = d.bool(forKey: Self.keyFollowUpWindow)
    }

    sessionCoordinator.configure(mode: onDemandAudioPolicy, useA2DPForDockedTTS: useA2DPForDockedTTS)
    wireCallbacks()
    installLifecycleObservers()
  }

  deinit {
    engineWatchTimer?.invalidate()
    metalPromptDismissTask?.cancel()
    for obs in observers { NotificationCenter.default.removeObserver(obs) }
  }

  func acceptMetalSwitchPrompt() {
    guard let prompt = metalSwitchPrompt else { return }
    dismissMetalSwitchPrompt()
    guard UIApplication.shared.applicationState == .active,
          autoSwitchComputeOnBackground,
          llm.nGpuLayers > 0,
          llm.loadedBackend?.requiresDownload == true,
          llm.activeRuntimeGpuLayers == 0,
          !llm.isGenerating
    else { return }
    Task { await llm.switchRuntimeGpuLayers(prompt.targetGpuLayers, reason: "Unlock prompt") }
  }

  func dismissMetalSwitchPrompt() {
    metalPromptDismissTask?.cancel()
    metalPromptDismissTask = nil
    if metalSwitchPrompt != nil {
      metalSwitchPrompt = nil
    }
  }

  // MARK: - User Actions

  func setAudioEngineMode(_ next: VoiceEngineMode) {
    guard audioEngineMode != next else { return }
    let wasArmed = isRideVoiceArmed
    let wasRecording = stt.isRecording
    if wasArmed {
      Task {
        await stopRideVoice(reason: "Switching audio mode")
        audioEngineMode = next
        await startRideVoice()
      }
    } else if wasRecording {
      stt.stopRecording()
      audioEngineMode = next
    } else {
      audioEngineMode = next
    }
  }

  func toggleRideVoice() {
    if isRideVoiceArmed {
      Task { await stopRideVoice(reason: "Stopped by rider") }
    } else {
      Task { await startRideVoice() }
    }
  }

  func startRideVoice() async {
    guard !isRideVoiceArmed else { return }
    await cancelActiveNavCueAsync(clearDeferred: false)
    ridePhase = .arming
    statusBanner = "Preparing Ride Voice stack…"

    // Ensure STT, LLM, and TTS match current selection & readiness.
    await loadMissingStack(forRideArm: true)
    guard ridePhase == .arming else { return }

    guard stt.isReadyForMic && llm.isReady else {
      ridePhase = .off
      statusBanner = "Load STT and LLM first."
      return
    }

    let isAppActive = UIApplication.shared.applicationState == .active
    let targetLayers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: llm.nGpuLayers,
      isRideArmed: true,
      autoSwitchOnBackground: autoSwitchComputeOnBackground,
      isAppActive: isAppActive)
    if llm.activeRuntimeGpuLayers != targetLayers {
      await llm.switchRuntimeGpuLayers(targetLayers, reason: targetLayers == 0 ? "Ride Voice CPU-safe" : "Foreground Metal")
    }
    guard ridePhase == .arming else { return }

    bikeWasConnectedInSession = RideVoicePolicy.shouldTrackBikeConnection(hondaSnapshot: honda.snapshot)
    honda.setRideArmed(true)
    if honda.snapshot.canRequestMode && !honda.snapshot.isReady {
      honda.requestPhoneMode()
    }

    startEngineNoiseMonitor()
    rideLogger?.beginTrigger(.rideVoice)

    switch audioEngineMode {
    case .alwaysOnGated:
      wireAlwaysOnSTT()
      stt.setRunningEngineBoost(telemetry.hasRunningEngine())
      let started = await stt.startRecording(configureAudioSession: true)
      guard ridePhase == .arming else {
        stt.stopRecording()
        stopEngineNoiseMonitor()
        honda.setRideArmed(false)
        return
      }
      if started {
        ridePhase = .listeningGated
        statusBanner = "Ride Voice active (Always-On Gated)"
      } else {
        await stopRideVoice(reason: "Mic start failed")
      }

    case .entOnDemand:
      stt.stopRecording()
      StreamingAudioPlayer.deactivateAudioSession()
      if bikeWasConnectedInSession && !honda.snapshot.isReady {
        ridePhase = .waitingBikeReconnect
        statusBanner = "Waiting for Honda Ready…"
      } else {
        ridePhase = .entReady
        statusBanner = "ENT Ready (mic off, tap ENT to ask)"
      }
    }
  }

  func stopRideVoice(reason: String = "Stopped") async {
    stopEngineNoiseMonitor()
    await cancelActiveNavCueAsync(clearDeferred: true)
    cancelActiveTurn(reason: "ride_stopped")
    honda.setRideArmed(false)
    bikeWasConnectedInSession = false

    stt.onLineStarted = nil
    stt.onLineCompleted = nil
    stt.stopRecording()
    if audioEngineMode == .alwaysOnGated {
      StreamingAudioPlayer.deactivateAudioSession()
    }
    ridePhase = .off
    statusBanner = reason
    rideLogger?.endTrigger(.rideVoice, reason: reason)

    // Restore user's foreground Metal preference if returning to unlocked idle.
    let isAppActive = UIApplication.shared.applicationState == .active
    let targetLayers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: llm.nGpuLayers,
      isRideArmed: false,
      autoSwitchOnBackground: autoSwitchComputeOnBackground,
      isAppActive: isAppActive)
    if llm.isReady && llm.activeRuntimeGpuLayers != targetLayers {
      await llm.switchRuntimeGpuLayers(targetLayers, reason: "Ride Voice ended")
    }
  }

  /// Foreground non-Ride Voice toggle (used by the Pipeline quick mic button).
  func toggleForegroundVoiceAgent() async {
    if isRideVoiceArmed {
      await stopRideVoice(reason: "Stopped")
      return
    }
    if audioEngineMode == .entOnDemand {
      await startRideVoice()
      return
    }
    if stt.isRecording {
      stopEngineNoiseMonitor()
      stt.stopRecording()
      statusBanner = "Paused"
    } else {
      await cancelActiveNavCueAsync(clearDeferred: false)
      await loadMissingStack(forRideArm: false)
      guard stt.isReadyForMic && llm.isReady else {
        statusBanner = "Load STT and LLM first."
        return
      }
      wireAlwaysOnSTT()
      stt.setRunningEngineBoost(telemetry.hasRunningEngine())
      let started = await stt.startRecording(configureAudioSession: true)
      if started {
        startEngineNoiseMonitor()
        statusBanner = "Listening (Always-On Gated)"
      } else {
        statusBanner = "Mic start failed"
      }
    }
  }

  /// Handles both real Honda ENT short taps and on-screen simulated ENT taps.
  func triggerEntTap() {
    // Allow accepting a faster alternate route during its 10s window without waking the mic.
    if navigation?.consumePendingEntConfirmation() == true {
      lastLoggedHondaState = honda.snapshot.state
      rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: "accept_alt")
      statusBanner = "Switched to faster route via ENT"
      return
    }

    switch audioEngineMode {
    case .alwaysOnGated:
      if activeNavCueToken != nil {
        lastLoggedHondaState = honda.snapshot.state
        rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: "cancel_nav_cue")
        Task { @MainActor [weak self] in
          guard let self else { return }
          await self.cancelActiveNavCueAsync(clearDeferred: false)
          if self.isRideVoiceArmed && self.ridePhase == .thinking && self.alwaysOnTurnID == nil {
            self.ridePhase = .listeningGated
          }
          if self.isRideVoiceArmed && self.stt.isRecording && !self.ridePhase.isInteractiveVoiceActive {
            self.stt.setMuted(false)
          }
          self.statusBanner = "Nav cue interrupted via ENT"
        }
      } else if llm.isGenerating || tts.isSpeaking {
        lastLoggedHondaState = honda.snapshot.state
        rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: "barge_in")
        cancelActiveTurn(reason: "ent_barge_in")
        statusBanner = "Turn interrupted via ENT"
      } else if isRideVoiceArmed && ridePhase == .entReady {
        lastLoggedHondaState = honda.snapshot.state
        rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: "start_turn_fallback")
        // Locked Always-On reconnect fallback routes ENT taps through CallKit HFP.
        startOnDemandEntTurn()
      } else if isRideVoiceArmed && stt.isRecording {
        stt.setMuted(!stt.isMicMuted)
        lastLoggedHondaState = honda.snapshot.state
        rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: stt.isMicMuted ? "mute_mic" : "unmute_mic")
        statusBanner = stt.isMicMuted ? "Mic muted (tap ENT to resume)" : "Listening (Gated)"
      } else {
        lastLoggedHondaState = honda.snapshot.state
        rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: "arm_voice")
        Task { await startRideVoice() }
      }

    case .entOnDemand:
      guard isRideVoiceArmed else {
        lastLoggedHondaState = honda.snapshot.state
        rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: "arm_voice")
        Task { await startRideVoice() }
        return
      }
      switch ridePhase {
      case .entReady:
        lastLoggedHondaState = honda.snapshot.state
        rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: "start_turn")
        startOnDemandEntTurn()
      case .activatingAudio, .listeningTurn, .listeningFollowUp, .thinking, .speaking:
        lastLoggedHondaState = honda.snapshot.state
        rideLogger?.recordHondaEvent(state: honda.snapshot.state, entAction: "cancel_turn")
        cancelActiveTurn(reason: "ent_cancel")
        ridePhase = .entReady
        statusBanner = "Cancelled · ENT Ready"
      case .waitingBikeReconnect:
        statusBanner = "Waiting for Honda Ready…"
      case .arming, .off, .listeningGated:
        break
      }
    }
  }

  // MARK: - Private: Always-On Gated Wiring

  private func wireAlwaysOnSTT() {
    stt.onLineStarted = nil
    stt.onLineCompleted = { [weak self] record in
      guard let self, self.alwaysOnTurnTask == nil else {
        print("PIPELINE: skipped overlapping transcript while turn active: \(record.text)")
        return
      }
      let turnID = UUID()
      self.alwaysOnTurnID = turnID
      let task = Task { @MainActor [weak self] in
        guard let self else { return }
        defer {
          if self.alwaysOnTurnID == turnID {
            self.alwaysOnTurnID = nil
            self.alwaysOnTurnTask = nil
          }
        }
        await self.cancelActiveNavCueAsync(clearDeferred: false)
        guard self.alwaysOnTurnID == turnID, !Task.isCancelled else { return }
        await self.ensureCpuIfLockedBeforeTurn(reason: "Locked safety guard")
        guard self.alwaysOnTurnID == turnID, !Task.isCancelled else { return }
        self.stt.setRunningEngineBoost(self.telemetry.hasRunningEngine())
        if self.isRideVoiceArmed { self.ridePhase = .thinking }
        await self.llm.handlePipelineTranscript(
          record.text,
          sttLatencyMs: Double(record.latencyMs),
          tts: self.tts,
          telemetry: self.telemetry,
          navigation: self.navigation,
          configureAudioSessionForTTS: true,
          muteMic: { muted in self.stt.setMuted(muted) }
        )
        if self.alwaysOnTurnID == turnID
          && !Task.isCancelled
          && self.isRideVoiceArmed
          && self.audioEngineMode == .alwaysOnGated
          && self.ridePhase != .waitingBikeReconnect
        {
          self.ridePhase = .listeningGated
        }
      }
      self.alwaysOnTurnTask = task
    }
  }

  // MARK: - Private: ENT On-Demand Single-Turn Flow

  private func startOnDemandEntTurn() {
    guard onDemandTurnTask == nil else { return }
    let turnID = UUID()
    onDemandTurnID = turnID
    onDemandTurnTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.onDemandTurnID == turnID {
          self.onDemandTurnID = nil
          self.onDemandTurnTask = nil
        }
      }
      await self.runOnDemandEntTurn(turnID: turnID)
    }
  }

  private func runOnDemandEntTurn(turnID: UUID) async {
    await cancelActiveNavCueAsync(clearDeferred: false)
    guard onDemandTurnID == turnID, !Task.isCancelled else { return }
    ridePhase = .activatingAudio
    statusBanner = "Activating audio session…"
    stt.setRunningEngineBoost(telemetry.hasRunningEngine())

    do {
      let pipeline = try await sessionCoordinator.beginTurnAsync(
        mode: onDemandAudioPolicy,
        useA2DPForDockedTTS: useA2DPForDockedTTS)
      activePipeline = pipeline
    } catch {
      if onDemandTurnID == turnID && isRideVoiceArmed {
        ridePhase = .entReady
        statusBanner = "Audio activation failed: \(error.localizedDescription)"
        rideLogger?.recordError(subsystem: "audio", code: "activation_failed", message: error.localizedDescription, recoverable: true)
      }
      return
    }

    guard onDemandTurnID == turnID, !Task.isCancelled, isRideVoiceArmed else {
      if onDemandTurnID == turnID {
        sessionCoordinator.endTurn(reason: "cancelled_during_activation")
      }
      return
    }

    var isFollowUp = false
    var followUpCount = 0
    var endReason = "done"
    // Session-scoped follow-up memory: lives only for this ENT turn + its 8 s follow-ups,
    // and is destroyed automatically on timeout, cancel, filler exit, nav preemption, or disconnect.
    var sessionHistory = ConversationHistoryBuffer(maxTurns: ConversationHistoryBuffer.defaultMaxTurns)

    while onDemandTurnID == turnID && !Task.isCancelled && isRideVoiceArmed && ridePhase != .waitingBikeReconnect {
      if isFollowUp {
        // Brief acoustic tail before reopening mic so speaker/HFP echo doesn't self-trigger.
        try? await Task.sleep(nanoseconds: Self.followUpAcousticTailNs)
        guard onDemandTurnID == turnID, !Task.isCancelled, isRideVoiceArmed, ridePhase != .waitingBikeReconnect else { break }
        do {
          try await sessionCoordinator.prepareForFollowUpAsync()
        } catch {
          endReason = "followup_audio_failed"
          break
        }
      }

      guard let line = await listenForSingleUtterance(isFollowUp: isFollowUp),
            !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            onDemandTurnID == turnID,
            !Task.isCancelled, isRideVoiceArmed
      else {
        endReason = isFollowUp ? "followup_timeout" : "no_speech"
        break
      }

      // Stop looping on ambient helmet wind / filler fragments so CallKit cannot stay pinned open.
      if DeterministicIntentRouter.isFillerOnlyUtterance(line.text) {
        endReason = isFollowUp ? "followup_filler" : "filler"
        break
      }

      ridePhase = .thinking
      sessionCoordinator.setPhase(.thinking)
      statusBanner = "Answering: \(line.text)"
      await ensureCpuIfLockedBeforeTurn(reason: "Locked safety guard")
      guard onDemandTurnID == turnID, !Task.isCancelled, isRideVoiceArmed else { break }

      if let completed = await llm.handlePipelineTranscript(
        line.text,
        sttLatencyMs: Double(line.latencyMs),
        tts: tts,
        telemetry: telemetry,
        navigation: navigation,
        conversationHistory: sessionHistory.turns,
        configureAudioSessionForTTS: false,
        onBeforeTTSSpeak: { [weak self] in
          await MainActor.run {
            guard let self, self.onDemandTurnID == turnID, !Task.isCancelled else { return }
            self.ridePhase = .speaking
            self.statusBanner = "Speaking…"
          }
          await self?.sessionCoordinator.prepareForTTSAsync()
        }
      ), onDemandTurnID == turnID, !Task.isCancelled {
        sessionHistory.append(completed)
      }

      guard onDemandTurnID == turnID,
            followUpWindowEnabled,
            followUpCount < Self.maxFollowUpTurns,
            !Task.isCancelled,
            isRideVoiceArmed,
            ridePhase != .waitingBikeReconnect
      else {
        endReason = "done"
        break
      }
      isFollowUp = true
      followUpCount += 1
    }

    // If a nav cue or cancelActiveTurn invalidated this turnID, ownership moved elsewhere.
    guard onDemandTurnID == turnID else { return }
    sessionCoordinator.endTurn(reason: endReason)
    if isRideVoiceArmed && ridePhase != .waitingBikeReconnect {
      ridePhase = .entReady
      statusBanner = endReason == "no_speech" ? "No question heard · ENT Ready" : "ENT Ready"
    }
  }

  private func listenForSingleUtterance(isFollowUp: Bool) async -> CompletedLineRecord? {
    ridePhase = isFollowUp ? .listeningFollowUp : .listeningTurn
    statusBanner = isFollowUp ? "Follow-up open (8s, tap ENT to close)…" : "Speak now (8s window)…"

    let listenID = UUID()
    activeListenID = listenID
    let line: CompletedLineRecord? = await withCheckedContinuation { continuation in
      self.activeLineContinuation = continuation

      self.stt.onLineStarted = { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, self.activeListenID == listenID else { return }
          self.noSpeechTimer?.cancel()
          self.noSpeechTimer = nil
        }
      }
      self.stt.onLineCompleted = { [weak self] record in
        Task { @MainActor [weak self] in
          guard let self, self.activeListenID == listenID else { return }
          self.finishWaitingForSpeech(with: record)
        }
      }

      self.maxSpeechTimer = Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(Self.maxSpeechTimeoutSeconds * 1_000_000_000))
        guard !Task.isCancelled else { return }
        await MainActor.run {
          guard self?.activeListenID == listenID else { return }
          self?.finishWaitingForSpeech(with: nil)
        }
      }

      Task { @MainActor [weak self] in
        guard let self else { return }
        // Bypass RMS gate in ENT On-Demand so rider speech inside the 8s window starts immediately.
        let ok = await self.stt.startRecording(configureAudioSession: false, bypassGate: true)
        guard self.activeListenID == listenID, self.activeLineContinuation != nil, self.isRideVoiceArmed, !Task.isCancelled else {
          if ok { self.stt.stopRecording() }
          if self.activeListenID == listenID {
            self.finishWaitingForSpeech(with: nil)
          }
          return
        }
        guard ok else {
          self.finishWaitingForSpeech(with: nil)
          return
        }
        self.noSpeechTimer = Task { [weak self] in
          try? await Task.sleep(nanoseconds: UInt64(Self.noSpeechTimeoutSeconds * 1_000_000_000))
          guard !Task.isCancelled else { return }
          await MainActor.run {
            guard self?.activeListenID == listenID else { return }
            self?.finishWaitingForSpeech(with: nil)
          }
        }
      }
    }

    if activeListenID == listenID { activeListenID = nil }

    stt.onLineStarted = nil
    stt.onLineCompleted = nil
    stt.stopRecording()
    return line
  }

  private func finishWaitingForSpeech(with record: CompletedLineRecord?) {
    activeListenID = nil
    noSpeechTimer?.cancel()
    noSpeechTimer = nil
    maxSpeechTimer?.cancel()
    maxSpeechTimer = nil
    let cont = activeLineContinuation
    activeLineContinuation = nil
    cont?.resume(returning: record)
  }

  private func cancelActiveTurn(reason: String) {
    onDemandTurnID = nil
    onDemandTurnTask?.cancel()
    onDemandTurnTask = nil
    alwaysOnTurnID = nil
    alwaysOnTurnTask?.cancel()
    alwaysOnTurnTask = nil
    if activeNavCueToken != nil || activeNavCueTask != nil {
      activeNavCueToken = nil
      activeNavCuePriority = nil
      activeNavCueTask?.cancel()
      activeNavCueTask = nil
      activeNavCueStream = nil
      activeNavCueDidMuteMic = false
      activeNavCueActivatedPlayback = false
      activeNavCueAdoptedCoordinator = false
      activeNavCueDuplexActive = false
      activeNavCueWasMuted = false
      activeNavCueDidInterruptAssistant = false
      navigation?.clearActiveCueDispatch()
    }
    finishWaitingForSpeech(with: nil)
    llm.cancelGeneration()
    Task { await tts.stopSpeaking() }
    if audioEngineMode == .entOnDemand {
      stt.stopRecording()
      sessionCoordinator.endTurn(reason: reason)
    } else {
      stt.setMuted(false)
      if sessionCoordinator.state != .idle {
        sessionCoordinator.endTurn(reason: reason)
      }
    }
  }

  // MARK: - Private: Honda & Lifecycle Sync

  private func wireCallbacks() {
    honda.onShortEntTap = { [weak self] in
      self?.triggerEntTap()
    }

    honda.onStateTransition = { [weak self] snap in
      guard let self else { return }
      // Deduplicate unchanged state callbacks (e.g. ENT press/release gesture updates on Ready).
      if self.lastLoggedHondaState != snap.state {
        self.lastLoggedHondaState = snap.state
        self.rideLogger?.recordHondaEvent(state: snap.state, entAction: nil)
      }
      if snap.isConnected || snap.isReady {
        self.bikeWasConnectedInSession = true
      }
      guard self.isRideVoiceArmed else { return }
      let next = RideVoicePolicy.nextPhaseOnHondaTransition(
        currentPhase: self.ridePhase,
        engineMode: self.audioEngineMode,
        hondaSnapshot: snap,
        bikeWasConnectedInSession: self.bikeWasConnectedInSession)
      if next == .off {
        Task { await self.stopRideVoice(reason: snap.state) }
      } else if next == .waitingBikeReconnect && self.ridePhase != .waitingBikeReconnect {
        self.cancelActiveTurn(reason: "bike_disconnected")
        if self.audioEngineMode == .alwaysOnGated {
          // Keep duplex AVAudioEngine alive & muted during brief ignition brownouts so
          // background audio permission survives while screen is locked.
          self.stt.setMuted(true)
        }
        self.ridePhase = .waitingBikeReconnect
        self.statusBanner = "Bike disconnected · waiting to re-arm"
      } else if next != self.ridePhase && self.ridePhase == .waitingBikeReconnect {
        Task { await self.rearmAfterBikeReconnect(target: next) }
      }
    }

    sessionCoordinator.onStateChange = { [weak self] state, pipeline, _ in
      Task { @MainActor [weak self] in
        self?.coordinatorState = state
        self?.activePipeline = pipeline
      }
    }
    sessionCoordinator.onInterruption = { [weak self] reason in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.rideLogger?.recordError(subsystem: "audio", code: "interruption", message: reason, recoverable: true)
        if self.isRideVoiceArmed {
          self.cancelActiveTurn(reason: reason)
          if self.audioEngineMode == .entOnDemand {
            self.ridePhase = .entReady
            self.statusBanner = "Interrupted · ENT Ready"
          }
        }
      }
    }

    navigation?.isSpeechAllowed = { [weak self] in
      guard let self else { return false }
      return NavigationSpeechPolicy.canSpeakProactiveCue(
        isNavMuted: self.navigation?.options.isMuted ?? false,
        isUserSpeaking: self.stt.isUserSpeaking,
        isLLMGenerating: self.llm.isGenerating,
        isTTSSpeaking: self.tts.isSpeaking,
        isTTSSweeping: self.tts.isSweeping,
        ridePhase: self.ridePhase,
        hasActiveNavCue: self.activeNavCueToken != nil
      )
    }
    navigation?.speechDecision = { [weak self] cue in
      guard let self, let nav = self.navigation else { return .drop }
      return NavigationSpeechPolicy.decision(
        for: cue,
        isFresh: nav.isCueFresh(cue),
        isNavMuted: nav.options.isMuted,
        isTTSReady: self.tts.isReady,
        isUserSpeaking: self.stt.isUserSpeaking,
        isLLMGenerating: self.llm.isGenerating,
        isTTSSpeaking: self.tts.isSpeaking,
        isTTSSweeping: self.tts.isSweeping,
        ridePhase: self.ridePhase,
        activeNavCuePriority: self.activeNavCueToken != nil ? self.activeNavCuePriority : nil
      )
    }
    navigation?.onSpeakCue = { [weak self] cue, decision in
      await self?.speakProactiveNavigationCue(cue, decision: decision)
    }
    navigation?.onCancelActiveCue = { [weak self] in
      self?.cancelActiveNavCueFromNavigation()
    }
    navigation?.onNavigationActiveChanged = { [weak self] active in
      self?.syncDynamicKeyterms(navigationActive: active)
    }
  }

  private func syncDynamicKeyterms(navigationActive: Bool) {
    let base = stt.parsedKeyterms
    if navigationActive {
      let routeTerms = (navigation?.destinationLabel ?? "")
        .components(separatedBy: CharacterSet.letters.inverted)
        .filter { $0.count >= 4 }
        .prefix(4)
      stt.applyDynamicKeyterms(base + STTSession.navigationKeyterms + routeTerms)
    } else {
      stt.applyDynamicKeyterms(base)
    }
  }

  private func clearActiveNavCueState() {
    activeNavCueToken = nil
    activeNavCuePriority = nil
    activeNavCueTask = nil
    activeNavCueStream = nil
    activeNavCueDidMuteMic = false
    activeNavCueActivatedPlayback = false
    activeNavCueAdoptedCoordinator = false
    activeNavCueDuplexActive = false
    activeNavCueWasMuted = false
    activeNavCueDidInterruptAssistant = false
  }

  private func cancelActiveNavCueFromNavigation() {
    let hadActive = activeNavCueToken != nil || activeNavCueTask != nil
    let ownedStream = activeNavCueStream
    let didMuteMic = activeNavCueDidMuteMic
    let activatedPlayback = activeNavCueActivatedPlayback
    let adoptedCoordinator = activeNavCueAdoptedCoordinator
    let didInterrupt = activeNavCueDidInterruptAssistant
    let oldTask = activeNavCueTask
    clearActiveNavCueState()
    oldTask?.cancel()
    guard hadActive else { return }

    tts.player.stop()
    if didInterrupt && isRideVoiceArmed && audioEngineMode == .alwaysOnGated && ridePhase == .thinking && alwaysOnTurnID == nil {
      ridePhase = .listeningGated
    }
    if adoptedCoordinator && onDemandTurnID == nil {
      sessionCoordinator.endTurn(reason: "nav_cue_cancelled")
      if isRideVoiceArmed && ridePhase != .waitingBikeReconnect {
        ridePhase = .entReady
      }
    }
    if didMuteMic
      && stt.isRecording
      && !ridePhase.isInteractiveVoiceActive
      && ridePhase != .waitingBikeReconnect
      && (didInterrupt || !llm.isGenerating)
    {
      stt.setMuted(false)
    }
    if activatedPlayback && !stt.isRecording && !ridePhase.isInteractiveVoiceActive && !llm.isGenerating {
      deactivateNavPlaybackSessionAsync()
    }
    Task { @MainActor [weak self] in
      if let ownedStream {
        await ownedStream.cancel()
      }
      guard let self,
            self.activeNavCueToken == nil,
            !self.ridePhase.isInteractiveVoiceActive,
            !self.llm.isGenerating
      else { return }
      self.tts.finishLiveSpeakingState()
    }
  }

  private func cancelActiveNavCueAsync(clearDeferred: Bool) async {
    let hadActive = activeNavCueToken != nil || activeNavCueTask != nil
    let ownedStream = activeNavCueStream
    let adoptedCoordinator = activeNavCueAdoptedCoordinator
    let didInterrupt = activeNavCueDidInterruptAssistant
    let oldTask = activeNavCueTask
    clearActiveNavCueState()
    oldTask?.cancel()
    if clearDeferred {
      navigation?.cancelPendingAndResetSpeakingCue(notifyHandler: false)
    } else {
      navigation?.clearActiveCueDispatch()
    }
    if adoptedCoordinator && onDemandTurnID == nil {
      sessionCoordinator.endTurn(reason: "nav_cue_cancelled")
      if isRideVoiceArmed && ridePhase != .waitingBikeReconnect {
        ridePhase = .entReady
      }
    }
    if didInterrupt && isRideVoiceArmed && audioEngineMode == .alwaysOnGated && ridePhase == .thinking && alwaysOnTurnID == nil {
      ridePhase = .listeningGated
    }
    guard hadActive else { return }
    if let ownedStream {
      await ownedStream.cancel()
      tts.player.stop()
      tts.finishLiveSpeakingState()
    } else {
      await tts.stopSpeaking()
    }
  }

  /// Plays proactive turn-by-turn cues directly through Phonon TTS (bypassing STT & LLM).
  /// Guarded by an ownership token (`activeNavCueToken`) so any preempting voice turn,
  /// `stopRideVoice()`, or nav mute cleanly cancels playback without its `defer` deactivating
  /// a newly started turn's `AVAudioSession`, resetting `isSpeaking`, or unmuting the mic.
  /// Imminent maneuver/hazard cues may interrupt an active assistant response while suppressing stale cues.
  private func speakProactiveNavigationCue(_ cue: NavigationCue, decision: NavigationSpeechDecision) async {
    guard tts.isReady else { return }
    guard navigation?.isCueFresh(cue) ?? true else {
      print("NAV_TTS: suppressed stale cue \(cue.kind.rawValue): \(cue.text)")
      return
    }

    switch decision {
    case .speakNow, .interruptAssistantAndSpeak, .preemptActiveNavCue:
      break
    case .deferNonCritical, .dropStale, .drop:
      return
    }

    let token = UUID()
    let preemptedTask: Task<Void, Never>?
    let preemptedStream: (any TTSLiveStream)?
    let duplexActive: Bool
    let wasMuted: Bool
    var activatedPlaybackSession: Bool
    let adoptedCoordinator: Bool
    let didInterruptAssistant: Bool

    if decision == .preemptActiveNavCue {
      preemptedTask = activeNavCueTask
      preemptedStream = activeNavCueStream
      duplexActive = activeNavCueDuplexActive
      wasMuted = activeNavCueWasMuted
      activatedPlaybackSession = activeNavCueActivatedPlayback
      adoptedCoordinator = activeNavCueAdoptedCoordinator
      didInterruptAssistant = activeNavCueDidInterruptAssistant
      clearActiveNavCueState()
      preemptedTask?.cancel()
    } else if decision == .interruptAssistantAndSpeak {
      preemptedTask = nil
      preemptedStream = nil
      duplexActive = stt.isRecording
      wasMuted = false
      activatedPlaybackSession = false
      adoptedCoordinator = (audioEngineMode == .entOnDemand && sessionCoordinator.state != .idle)
      didInterruptAssistant = true

      // Take ownership synchronously before cancelling the assistant turn so its unwinding
      // task cannot call `sessionCoordinator.endTurn`, reset `ridePhase`, or unmute the mic.
      alwaysOnTurnID = nil
      alwaysOnTurnTask?.cancel()
      alwaysOnTurnTask = nil
      onDemandTurnID = nil
      onDemandTurnTask?.cancel()
      onDemandTurnTask = nil
      finishWaitingForSpeech(with: nil)
      llm.cancelGeneration()
      if adoptedCoordinator {
        ridePhase = .speaking
        statusBanner = "Nav cue…"
      } else if duplexActive && isRideVoiceArmed {
        statusBanner = "Nav cue…"
      }
    } else {
      preemptedTask = nil
      preemptedStream = nil
      duplexActive = stt.isRecording
      wasMuted = stt.isMicMuted
      activatedPlaybackSession = false
      adoptedCoordinator = false
      didInterruptAssistant = false
    }

    activeNavCueToken = token
    activeNavCuePriority = cue.kind.speechPriority
    activeNavCueDuplexActive = duplexActive
    activeNavCueWasMuted = wasMuted
    activeNavCueActivatedPlayback = activatedPlaybackSession
    activeNavCueAdoptedCoordinator = adoptedCoordinator
    activeNavCueDidInterruptAssistant = didInterruptAssistant
    if duplexActive && didInterruptAssistant {
      activeNavCueDidMuteMic = true
    }

    let task = Task { @MainActor [weak self] in
      guard let self else { return }

      defer {
        let wasTokenOwner = self.activeNavCueToken == token
        let stillOwnsLine = wasTokenOwner && !Task.isCancelled
        if wasTokenOwner {
          self.clearActiveNavCueState()
        }
        if stillOwnsLine {
          self.tts.finishLiveSpeakingState()
          if adoptedCoordinator {
            self.sessionCoordinator.endTurn(reason: "nav_cue_interrupt")
            if self.isRideVoiceArmed && self.ridePhase != .waitingBikeReconnect {
              self.ridePhase = .entReady
              self.statusBanner = "Nav cue · ENT Ready"
            }
          } else if duplexActive {
            if didInterruptAssistant && self.isRideVoiceArmed && self.audioEngineMode == .alwaysOnGated && self.ridePhase == .thinking {
              self.ridePhase = .listeningGated
              self.statusBanner = "Listening (Gated)"
            }
            if (didInterruptAssistant || !wasMuted)
              && self.stt.isRecording
              && !self.ridePhase.isInteractiveVoiceActive
              && self.ridePhase != .waitingBikeReconnect
            {
              self.stt.setMuted(false)
            }
          } else if activatedPlaybackSession {
            self.deactivateNavPlaybackSessionAsync()
          }
        } else if wasTokenOwner && adoptedCoordinator && self.onDemandTurnID == nil {
          // Ensure an external task cancellation never leaks an adopted CallKit session.
          self.sessionCoordinator.endTurn(reason: "nav_cue_cancelled")
          if self.isRideVoiceArmed && self.ridePhase != .waitingBikeReconnect {
            self.ridePhase = .entReady
          }
        }
      }

      if decision == .preemptActiveNavCue {
        if let preemptedStream {
          await preemptedStream.cancel()
        }
        self.tts.player.stop()
      } else if didInterruptAssistant {
        await self.tts.stopSpeaking()
      }

      guard self.activeNavCueToken == token && !Task.isCancelled else { return }
      if let staleReason = self.navigation?.cueStaleReason(cue) {
        print("NAV_TTS: suppressed stale cue after cancel \(cue.kind.rawValue) (\(staleReason)): \(cue.text)")
        self.rideLogger?.recordNavCue(RideNavCuePayload(
          cueID: cue.id.uuidString,
          cueKind: cue.kind.rawValue,
          text: cue.text,
          decision: "dropStale",
          staleReason: "post_cancel:\(staleReason)",
          targetStepIndex: cue.targetStepIndex,
          targetAlongM: cue.targetAlongM,
          currentAlongM: nil,
          speedKmh: nil,
          routeID: cue.routeID?.uuidString
        ))
        return
      }

      if adoptedCoordinator {
        await self.sessionCoordinator.prepareForTTSAsync()
        guard self.activeNavCueToken == token && !Task.isCancelled else { return }
        if let staleReason = self.navigation?.cueStaleReason(cue) {
          print("NAV_TTS: suppressed stale cue after TTS prep \(cue.kind.rawValue) (\(staleReason)): \(cue.text)")
          self.rideLogger?.recordNavCue(RideNavCuePayload(
            cueID: cue.id.uuidString,
            cueKind: cue.kind.rawValue,
            text: cue.text,
            decision: "dropStale",
            staleReason: "post_prep:\(staleReason)",
            targetStepIndex: cue.targetStepIndex,
            targetAlongM: cue.targetAlongM,
            currentAlongM: nil,
            speedKmh: nil,
            routeID: cue.routeID?.uuidString
          ))
          return
        }
      } else if duplexActive {
        if !self.stt.isMicMuted {
          self.stt.setMuted(true)
          self.activeNavCueDidMuteMic = true
        }
      } else if !activatedPlaybackSession {
        let activateError = await self.activateNavPlaybackSessionAsync()
        guard self.activeNavCueToken == token && !Task.isCancelled else {
          if activateError == nil {
            self.deactivateNavPlaybackSessionAsync()
          }
          return
        }
        if let activateError {
          print("NAV_TTS: AVAudioSession playback error: \(activateError.localizedDescription)")
          self.rideLogger?.recordError(subsystem: "audio", message: "nav_tts_session: \(activateError.localizedDescription)", recoverable: true)
          return
        }
        activatedPlaybackSession = true
        self.activeNavCueActivatedPlayback = true
      }

      guard self.activeNavCueToken == token && !Task.isCancelled else { return }

      do {
        guard let stream = try await self.tts.openLiveStream(configureAudioSession: false, onFirstAudioChunk: {}) else {
          return
        }
        guard self.activeNavCueToken == token && !Task.isCancelled else {
          await stream.cancel()
          return
        }
        self.activeNavCueStream = stream
        stream.enqueue(cue.text)
        let summary = await stream.finish()
        guard self.activeNavCueToken == token && !Task.isCancelled else { return }
        let timeout = max(3.0, summary.totalAudioSec + 2.0)
        _ = await self.tts.player.waitUntilDrained(timeoutSeconds: timeout)
        guard self.activeNavCueToken == token && !Task.isCancelled else { return }
        try? await Task.sleep(nanoseconds: duplexActive ? 250_000_000 : 120_000_000)
      } catch {
        print("NAV_TTS: failed to speak cue: \(error.localizedDescription)")
        self.rideLogger?.recordError(subsystem: "tts", message: "nav_tts_speak: \(error.localizedDescription)", recoverable: true)
      }
    }
    activeNavCueTask = task
    await task.value
  }

  /// Runs AVAudioSession activation on a dedicated background queue so a slow or stalled
  /// background route change in mediaserverd can never freeze `@MainActor` (ENT / logger).
  private func activateNavPlaybackSessionAsync() async -> Error? {
    await withCheckedContinuation { continuation in
      navSessionQueue.async {
        let session = AVAudioSession.sharedInstance()
        do {
          try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
          try session.setActive(true)
          StreamingAudioPlayer.overrideToSpeakerIfInternalRoute(for: session)
          continuation.resume(returning: nil)
        } catch {
          continuation.resume(returning: error)
        }
      }
    }
  }

  private func deactivateNavPlaybackSessionAsync() {
    navSessionQueue.async {
      StreamingAudioPlayer.deactivateAudioSession()
    }
  }

  private func rearmAfterBikeReconnect(target: RideVoicePhase) async {
    guard isRideVoiceArmed else { return }
    switch audioEngineMode {
    case .entOnDemand:
      ridePhase = .entReady
      statusBanner = "Bike reconnected · ENT Ready"
    case .alwaysOnGated:
      if stt.isRecording {
        wireAlwaysOnSTT()
        stt.setMuted(false)
        ridePhase = .listeningGated
        statusBanner = "Bike reconnected · Listening"
      } else if UIApplication.shared.applicationState == .active {
        wireAlwaysOnSTT()
        let ok = await stt.startRecording(configureAudioSession: true)
        if ok {
          ridePhase = .listeningGated
          statusBanner = "Bike reconnected · Listening"
        } else {
          ridePhase = .waitingBikeReconnect
          statusBanner = "Unlock iPhone or switch to On-Demand CallKit"
        }
      } else {
        ridePhase = .entReady
        statusBanner = "Bike reconnected (locked) · ENT tap uses CallKit"
      }
    }
  }

  private func installLifecycleObservers() {
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
        guard let self else { return }
        MainActor.assumeIsolated {
          self.llm.beginBackgroundLeaseIfNeeded(name: "MotoCue.MetalToCPU.BG")
        }
        Task { @MainActor [weak self] in
          await self?.handleTransitionToBackground(reason: "Entered Background")
        }
      },
      center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { [weak self] _ in
        guard let self else { return }
        MainActor.assumeIsolated {
          self.llm.beginBackgroundLeaseIfNeeded(name: "MotoCue.MetalToCPU.Lock")
        }
        Task { @MainActor [weak self] in
          await self?.handleTransitionToBackground(reason: "Device locked")
        }
      },
      center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.handleDidBecomeActive()
        }
      },
    ]
  }

  func handleScenePhaseChange(_ phase: ScenePhase) {
    switch phase {
    case .inactive:
      // Do not trigger GPU↔CPU churn on transient overlays (Control Center, banners, app switcher peek).
      break
    case .background:
      llm.beginBackgroundLeaseIfNeeded(name: "MotoCue.SceneBackground")
      Task { @MainActor [weak self] in
        await self?.handleTransitionToBackground(reason: "Scene background")
      }
    case .active:
      handleDidBecomeActive()
    @unknown default:
      break
    }
  }

  private func handleTransitionToBackground(reason: String) async {
    dismissMetalSwitchPrompt()
    let alreadyBackground = isInBackground
    isInBackground = true

    if alreadyBackground && !llm.isLoading && !llm.isSwitchingCompute && llm.activeRuntimeGpuLayers == 0 {
      llm.releaseBackgroundLeaseIfIdle()
      return
    }
    if alreadyBackground && !llm.hasOrLoadingGGUF {
      llm.releaseBackgroundLeaseIfIdle()
      return
    }
    if alreadyBackground {
      return
    }

    let action = RideVoicePolicy.backgroundLLMAction(
      hasOrLoadingGGUF: llm.hasOrLoadingGGUF,
      activeRuntimeGpuLayers: llm.activeRuntimeGpuLayers,
      savedGpuLayers: llm.nGpuLayers,
      isLoadingOrSwitching: llm.isLoading || llm.isSwitchingCompute,
      isRideArmed: isRideVoiceArmed,
      isMicRecording: stt.isRecording,
      autoSwitchOnBackground: autoSwitchComputeOnBackground
    )

    if audioEngineMode == .alwaysOnGated && stt.isRecording {
      stt.verifyMicCaptureAliveAfterLifecycleChange(staleThresholdSec: nil)
    }

    switch action {
    case .none:
      llm.releaseBackgroundLeaseIfIdle()
    case .unloadIdle:
      await llm.requestIdleUnload(reason: reason)
    case .switchToCPU:
      await llm.switchRuntimeGpuLayers(0, reason: reason)
      if UIApplication.shared.applicationState == .active && !isInBackground {
        maybePresentMetalSwitchPrompt()
      }
    }
  }

  private func ensureCpuIfLockedBeforeTurn(reason: String) async {
    guard UIApplication.shared.applicationState != .active,
          llm.loadedBackend?.requiresDownload == true,
          llm.activeRuntimeGpuLayers != 0
    else { return }
    await llm.switchRuntimeGpuLayers(0, reason: reason)
  }

  private func handleDidBecomeActive() {
    guard isInBackground else { return }
    isInBackground = false
    if audioEngineMode == .alwaysOnGated && stt.isRecording {
      stt.verifyMicCaptureAliveAfterLifecycleChange(staleThresholdSec: 2.5)
    }
    maybePresentMetalSwitchPrompt()
  }

  private func maybePresentMetalSwitchPrompt() {
    guard RideVoicePolicy.shouldOfferMetalSwitchOnUnlock(
      autoSwitchOnBackground: autoSwitchComputeOnBackground,
      savedGpuLayers: llm.nGpuLayers,
      hasLoadedGGUF: llm.loadedBackend?.requiresDownload == true,
      activeRuntimeGpuLayers: llm.activeRuntimeGpuLayers,
      isLoadingOrSwitching: llm.isLoading || llm.isSwitchingCompute,
      isGenerating: llm.isGenerating
    ) else { return }
    guard metalSwitchPrompt == nil else { return }

    let duration = Self.metalSwitchPromptDurationSec
    let prompt = MetalSwitchPromptState(
      targetGpuLayers: llm.nGpuLayers,
      durationSec: duration,
      expiresAt: Date().addingTimeInterval(duration)
    )
    metalSwitchPrompt = prompt
    metalPromptDismissTask?.cancel()
    metalPromptDismissTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
      guard !Task.isCancelled else { return }
      await MainActor.run {
        if self?.metalSwitchPrompt?.id == prompt.id {
          self?.dismissMetalSwitchPrompt()
        }
      }
    }
  }

  private func syncComputeForCurrentLifecycle(reason: String) async {
    guard llm.loadedBackend?.requiresDownload == true else { return }
    let isAppActive = UIApplication.shared.applicationState == .active
    let targetLayers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: llm.nGpuLayers,
      isRideArmed: isRideVoiceArmed,
      autoSwitchOnBackground: autoSwitchComputeOnBackground,
      isAppActive: isAppActive)
    guard llm.activeRuntimeGpuLayers != targetLayers || llm.isLoading || llm.isSwitchingCompute else { return }
    await llm.switchRuntimeGpuLayers(targetLayers, reason: reason)
  }

  private func loadMissingStack(forRideArm: Bool) async {
    let isAppActive = UIApplication.shared.applicationState == .active
    let targetLayers = RideVoicePolicy.effectiveGpuLayers(
      savedGpuLayers: llm.nGpuLayers,
      isRideArmed: forRideArm,
      autoSwitchOnBackground: autoSwitchComputeOnBackground,
      isAppActive: isAppActive)

    let plan = StackLoadPlan.compute(
      forceReload: false,
      sttReady: stt.isReadyForMic,
      sttLoadedModel: stt.loadedModel,
      sttSelectedModel: stt.selectedModel,
      sttLoadedSingleThreadORT: stt.loadedSingleThreadORT,
      sttSingleThreadORT: stt.singleThreadORT,
      llmReady: llm.isReady,
      llmLoadedBackend: llm.loadedBackend,
      llmSelectedBackend: llm.selectedBackend,
      llmActiveGpuLayers: llm.activeRuntimeGpuLayers,
      llmTargetGpuLayers: targetLayers,
      llmLoadedCpuThreads: llm.loadedCpuThreads,
      llmCpuThreads: llm.cpuThreads,
      ttsReady: tts.isReady,
      ttsLoadedBackend: tts.loadedBackend,
      ttsSelectedBackend: tts.selectedBackend,
      ttsLoadedPhononMimiMode: tts.loadedPhononMimiMode,
      ttsPhononMimiMode: tts.phononMimiMode
    )
    guard plan.needsAnyAction else { return }

    async let sttTask: Void = executeSTTPlan(plan.stt)
    async let llmTask: Void = executeLLMPlan(plan.llm)
    async let ttsTask: Void = executeTTSPlan(plan.tts)
    _ = await (sttTask, llmTask, ttsTask)
  }

  private func executeSTTPlan(_ action: StackComponentAction) async {
    if action == .load { await stt.loadSelectedModel() }
    if navigation?.isNavigating == true {
      syncDynamicKeyterms(navigationActive: true)
    }
  }

  private func executeLLMPlan(_ action: LLMStackLoadAction) async {
    if audioEngineMode == .alwaysOnGated && stt.isRecording {
      stt.verifyMicCaptureAliveAfterLifecycleChange(staleThresholdSec: nil)
    }

    switch action {
    case .skip:
      break
    case .switchGpuLayers(let layers):
      await llm.switchRuntimeGpuLayers(layers, reason: "Stack sync")
    case .load(let layers):
      await llm.loadSelectedBackend(runtimeGpuLayersOverride: layers)
    }
  }

  private func executeTTSPlan(_ action: StackComponentAction) async {
    if action == .load { await tts.loadSelectedBackend() }
  }

  private func startEngineNoiseMonitor() {
    engineWatchTimer?.invalidate()
    engineWatchTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.stt.setRunningEngineBoost(self.telemetry.hasRunningEngine())
      }
    }
  }

  private func stopEngineNoiseMonitor() {
    engineWatchTimer?.invalidate()
    engineWatchTimer = nil
    stt.setRunningEngineBoost(false)
  }
}
