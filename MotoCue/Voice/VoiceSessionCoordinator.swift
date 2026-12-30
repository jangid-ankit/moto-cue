import AVFoundation
import Foundation
import UIKit

/// User-selectable voice audio session mode for on-demand ENT turns.
enum VoiceAudioMode: String, CaseIterable, Identifiable, Sendable {
  case automatic
  case callKitHFP
  case directDocked

  var id: String { rawValue }

  var label: String {
    switch self {
    case .automatic: return "Automatic"
    case .callKitHFP: return "CallKit HFP"
    case .directDocked: return "Direct"
    }
  }

  /// Resolves the concrete pipeline ONCE at trigger time so the turn never
  /// switches mid-interaction if the screen locks or unlocks.
  static func resolve(
    mode: VoiceAudioMode,
    isAppActive: Bool
  ) -> ResolvedAudioPipeline {
    switch mode {
    case .callKitHFP:
      return .callKitHFP
    case .directDocked:
      return .directDocked
    case .automatic:
      return isAppActive ? .directDocked : .callKitHFP
    }
  }
}

enum ResolvedAudioPipeline: String, Sendable {
  case callKitHFP
  case directDocked
}

enum VoiceSessionState: String, Sendable {
  case idle
  case activating
  case listening
  case thinking
  case speaking
  case ending
}

struct AudioRouteSnapshot: Sendable {
  let inputs: [String]
  let outputs: [String]

  static func current() -> AudioRouteSnapshot {
    let route = AVAudioSession.sharedInstance().currentRoute
    return AudioRouteSnapshot(
      inputs: route.inputs.map { $0.portType.rawValue },
      outputs: route.outputs.map { $0.portType.rawValue }
    )
  }
}

/// Native coordinator for ENT On-Demand audio sessions.
/// - Zero idle microphone drain (activates only for a turn and deactivates afterward so A2DP music resumes).
/// - Single trigger resolution per turn (never switches CallKit ↔ Direct mid-turn).
/// - Safe teardown on errors, interruptions, `providerDidReset`, or activation timeout.
final class VoiceSessionCoordinator: @unchecked Sendable {
  static let shared = VoiceSessionCoordinator()

  private(set) var state: VoiceSessionState = .idle
  private(set) var activePipeline: ResolvedAudioPipeline?
  private(set) var configuredMode: VoiceAudioMode = .automatic
  private(set) var useA2DPForDockedTTS: Bool = true

  private let callKit = CallKitSessionController()
  private var interruptionObserver: NSObjectProtocol?
  private var routeChangeObserver: NSObjectProtocol?
  private var pendingActivation: ((Result<ResolvedAudioPipeline, Error>) -> Void)?

  var onStateChange: ((VoiceSessionState, ResolvedAudioPipeline?, String) -> Void)?
  var onInterruption: ((String) -> Void)?

  init() {
    callKit.onDidActivate = { [weak self] _ in
      self?.handleCallKitActivated()
    }
    callKit.onDidDeactivate = { [weak self] in
      self?.finishTeardown(reason: "callkit_deactivated")
    }
    callKit.onFailed = { [weak self] reason in
      self?.handleActivationFailure(reason: reason)
    }
    callKit.onDidReset = { [weak self] in
      self?.handleCallKitReset()
    }
    installObservers()
  }

  deinit {
    if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
    if let routeChangeObserver { NotificationCenter.default.removeObserver(routeChangeObserver) }
  }

  func configure(mode: VoiceAudioMode, useA2DPForDockedTTS: Bool) {
    dispatchPrecondition(condition: .onQueue(.main))
    self.configuredMode = mode
    self.useA2DPForDockedTTS = useA2DPForDockedTTS
  }

  func beginTurn(
    mode: VoiceAudioMode? = nil,
    useA2DPForDockedTTS: Bool? = nil,
    completion: @escaping (Result<ResolvedAudioPipeline, Error>) -> Void
  ) {
    dispatchPrecondition(condition: .onQueue(.main))
    guard state == .idle else {
      completion(.failure(Self.makeError(code: "SESSION_BUSY", message: "Voice session is already \(state.rawValue)")))
      return
    }

    if let mode { configuredMode = mode }
    if let useA2DPForDockedTTS { self.useA2DPForDockedTTS = useA2DPForDockedTTS }

    let isAppActive = UIApplication.shared.applicationState == .active
    let resolved = VoiceAudioMode.resolve(mode: configuredMode, isAppActive: isAppActive)

    if resolved == .directDocked && !isAppActive {
      emitState(reason: "blocked_direct_background")
      completion(.failure(Self.makeError(
        code: "DIRECT_BACKGROUND_BLOCKED",
        message: "Direct audio mode cannot start recording in background; switch to Automatic or CallKit HFP.")))
      return
    }

    activePipeline = resolved
    state = .activating
    emitState(reason: "begin_\(resolved.rawValue)")

    switch resolved {
    case .callKitHFP:
      pendingActivation = completion
      callKit.start(handleName: "moto-cue")
    case .directDocked:
      pendingActivation = completion
      activateDirectForASR()
    }
  }

  func beginTurnAsync(
    mode: VoiceAudioMode,
    useA2DPForDockedTTS: Bool
  ) async throws -> ResolvedAudioPipeline {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.main.async {
        self.beginTurn(mode: mode, useA2DPForDockedTTS: useA2DPForDockedTTS) { result in
          continuation.resume(with: result)
        }
      }
    }
  }

  func setPhase(_ next: VoiceSessionState) {
    dispatchPrecondition(condition: .onQueue(.main))
    guard state != .idle else { return }
    state = next
    emitState(reason: "phase_\(next.rawValue)")
  }

  func prepareForTTSAsync() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        self.prepareForTTS { _ in
          continuation.resume()
        }
      }
    }
  }

  func prepareForTTS(completion: @escaping (Result<Void, Error>) -> Void) {
    dispatchPrecondition(condition: .onQueue(.main))
    guard state != .idle, let pipeline = activePipeline else {
      completion(.success(()))
      return
    }

    state = .speaking
    emitState(reason: "prepare_tts")

    guard pipeline == .directDocked, useA2DPForDockedTTS else {
      completion(.success(()))
      return
    }

    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
      try session.setActive(true)
      StreamingAudioPlayer.overrideToSpeakerIfInternalRoute(for: session)
      // Brief settle window so A2DP profile handoff does not clip the first word.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
        guard let self, self.state == .speaking else {
          completion(.success(()))
          return
        }
        completion(.success(()))
      }
    } catch {
      emitState(reason: "a2dp_switch_failed")
      completion(.failure(Self.makeError(code: "TTS_SESSION_FAILED", message: error.localizedDescription)))
    }
  }

  /// Re-arms audio input for the 8-second follow-up window after TTS without
  /// tearing down an active CallKit HFP session.
  func prepareForFollowUpAsync() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      DispatchQueue.main.async {
        self.prepareForFollowUp { result in
          continuation.resume(with: result)
        }
      }
    }
  }

  func prepareForFollowUp(completion: @escaping (Result<Void, Error>) -> Void) {
    dispatchPrecondition(condition: .onQueue(.main))
    guard state != .idle, let pipeline = activePipeline else {
      completion(.failure(Self.makeError(code: "SESSION_IDLE", message: "No active turn for follow-up.")))
      return
    }

    if pipeline == .directDocked && useA2DPForDockedTTS {
      configurePlayAndRecordWithRetry(
        expectedState: { [weak self] in
          guard let self else { return false }
          return self.state != .idle && self.state != .ending && self.activePipeline == .directDocked
        },
        retriesRemaining: 2,
        onSuccess: { [weak self] in
          guard let self, self.state != .idle, self.state != .ending else {
            completion(.failure(Self.makeError(code: "SESSION_IDLE", message: "Turn cancelled during follow-up.")))
            return
          }
          self.state = .listening
          self.emitState(reason: "followup_listening")
          completion(.success(()))
        },
        onFailure: { [weak self] error in
          self?.emitState(reason: "followup_direct_failed")
          completion(.failure(Self.makeError(code: "FOLLOWUP_SESSION_FAILED", message: error.localizedDescription)))
        }
      )
      return
    }

    if pipeline == .callKitHFP {
      callKit.renewMaxCallTimer()
    }
    state = .listening
    emitState(reason: "followup_listening")
    completion(.success(()))
  }

  func endTurn(reason: String = "done") {
    dispatchPrecondition(condition: .onQueue(.main))
    if state == .idle && !callKit.isActiveOrActivating {
      callKit.endOrphanedCallsIfNeeded()
      return
    }

    let pending = pendingActivation
    pendingActivation = nil
    let pipeline = activePipeline
    state = .ending
    pending?(.failure(Self.makeError(code: "TURN_CANCELLED", message: "Voice turn cancelled (\(reason)).")))
    emitState(reason: "end_\(reason)")

    if pipeline == .callKitHFP || callKit.isActiveOrActivating {
      callKit.end()
    } else {
      deactivateDirectSession()
      finishTeardown(reason: reason)
    }
  }

  // MARK: - Private

  private func activateDirectForASR() {
    configurePlayAndRecordWithRetry(
      expectedState: { [weak self] in self?.state == .activating && self?.activePipeline == .directDocked },
      retriesRemaining: 2,
      onSuccess: { [weak self] in
        guard let self, self.state == .activating else { return }
        let completion = self.pendingActivation
        self.pendingActivation = nil
        self.state = .listening
        self.emitState(reason: "direct_activated")
        completion?(.success(.directDocked))
      },
      onFailure: { [weak self] error in
        guard let self else { return }
        let completion = self.pendingActivation
        self.pendingActivation = nil
        self.handleActivationFailure(reason: "direct_activate_failed:\(error.localizedDescription)")
        completion?(.failure(Self.makeError(code: "DIRECT_ACTIVATE_FAILED", message: error.localizedDescription)))
      }
    )
  }

  private func configurePlayAndRecordWithRetry(
    expectedState: @escaping () -> Bool,
    retriesRemaining: Int,
    onSuccess: @escaping () -> Void,
    onFailure: @escaping (Error) -> Void
  ) {
    guard expectedState() else { return }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .defaultToSpeaker])
      try session.setActive(true)
      StreamingAudioPlayer.overrideToSpeakerIfInternalRoute(for: session)
      onSuccess()
    } catch {
      if CallKitSessionController.isCannotInterruptOthers(error) && retriesRemaining > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
          guard self != nil else { return }
          self?.configurePlayAndRecordWithRetry(
            expectedState: expectedState,
            retriesRemaining: retriesRemaining - 1,
            onSuccess: onSuccess,
            onFailure: onFailure
          )
        }
        return
      }
      onFailure(error)
    }
  }

  private func deactivateDirectSession() {
    do {
      try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    } catch {
      print("VoiceSessionCoordinator: deactivate error: \(error.localizedDescription)")
    }
  }

  private func handleCallKitActivated() {
    guard state == .activating else { return }
    state = .listening
    emitState(reason: "callkit_activated")
    let pending = pendingActivation
    pendingActivation = nil
    pending?(.success(.callKitHFP))
  }

  private func handleActivationFailure(reason: String) {
    let pending = pendingActivation
    pendingActivation = nil
    activePipeline = nil
    state = .idle
    emitState(reason: reason)
    pending?(.failure(Self.makeError(code: "ACTIVATION_FAILED", message: reason)))
  }

  private func handleCallKitReset() {
    let pending = pendingActivation
    pendingActivation = nil
    activePipeline = nil
    state = .idle
    emitState(reason: "callkit_reset")
    pending?(.failure(Self.makeError(code: "CALLKIT_RESET", message: "CallKit provider reset.")))
    onInterruption?("callkit_reset")
  }

  private func finishTeardown(reason: String) {
    activePipeline = nil
    state = .idle
    emitState(reason: reason)
  }

  private func emitState(reason: String) {
    onStateChange?(state, activePipeline, reason)
  }

  private func installObservers() {
    interruptionObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] note in
      guard let self, self.state != .idle else { return }
      guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: raw)
      else { return }
      if type == .began {
        self.onInterruption?("audio_interruption_began")
        self.endTurn(reason: "interruption")
      }
    }

    routeChangeObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] _ in
      guard let self, self.state != .idle, self.state != .activating else { return }
      self.emitState(reason: "route_changed")
    }
  }

  private static func makeError(code: String, message: String) -> NSError {
    NSError(domain: "com.motocue.VoiceSession", code: 1, userInfo: [
      NSLocalizedDescriptionKey: message,
      "code": code,
    ])
  }
}
