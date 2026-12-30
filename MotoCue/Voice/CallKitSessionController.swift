import AVFoundation
import CallKit
import Foundation

/// Owns a local-only CallKit outgoing call used to activate and hold a
/// Bluetooth HFP audio session while the iPhone is locked or in a pocket.
///
/// Never calls `AVAudioSession.setActive(true)` directly — CallKit activates
/// the audio session and notifies `provider(_:didActivate:)`.
final class CallKitSessionController: NSObject, CXProviderDelegate {
  enum State: Equatable {
    case idle
    case activating(UUID)
    case active(UUID)
    case ending(UUID)
  }

  private let provider: CXProvider
  private let callController: CXCallController
  private(set) var state: State = .idle
  private var lastCallUUID: UUID?
  private var activationTimer: DispatchWorkItem?
  private var endWatchdogTimer: DispatchWorkItem?
  private var maxCallTimer: DispatchWorkItem?
  private let activationTimeout: TimeInterval = 5.0
  static let endTimeout: TimeInterval = 2.0
  static let maxCallDuration: TimeInterval = 90.0
  private var pendingConfigRetry: DispatchWorkItem?
  private var pendingStartRetry: DispatchWorkItem?

  static let cannotInterruptOthersCode = AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue // 560557684 ('!int')
  static let maximumCallGroupsReachedCode = CXErrorCodeRequestTransactionError.Code.maximumCallGroupsReached.rawValue // 7

  static func isCannotInterruptOthers(_ error: Error) -> Bool {
    let ns = error as NSError
    return ns.code == cannotInterruptOthersCode
  }

  static func isMaximumCallGroupsError(_ error: Error) -> Bool {
    let ns = error as NSError
    return ns.domain == CXErrorDomainRequestTransaction && ns.code == maximumCallGroupsReachedCode
  }

  static func shouldRetryStartAfterError(_ error: Error, alreadyRetried: Bool) -> Bool {
    !alreadyRetried && isMaximumCallGroupsError(error)
  }

  static func canRenewMaxCallTimer(state: State) -> Bool {
    if case .active = state { return true }
    return false
  }

  static func shouldTerminateOrphanedCalls(
    localStateIsIdle: Bool,
    observedCallCount: Int,
    hasLastCallUUID: Bool
  ) -> Bool {
    localStateIsIdle && (observedCallCount > 0 || hasLastCallUUID)
  }

  var onDidActivate: ((AVAudioSession) -> Void)?
  var onDidDeactivate: (() -> Void)?
  var onFailed: ((String) -> Void)?
  var onDidReset: (() -> Void)?

  override init() {
    let config = CXProviderConfiguration()
    config.supportsVideo = false
    config.maximumCallsPerCallGroup = 1
    config.maximumCallGroups = 1
    config.includesCallsInRecents = false
    config.supportedHandleTypes = [.generic]

    self.provider = CXProvider(configuration: config)
    self.callController = CXCallController()
    super.init()
    self.provider.setDelegate(self, queue: DispatchQueue.main)
  }

  deinit {
    activationTimer?.cancel()
    endWatchdogTimer?.cancel()
    maxCallTimer?.cancel()
    pendingConfigRetry?.cancel()
    pendingStartRetry?.cancel()
    provider.invalidate()
  }

  var isActiveOrActivating: Bool {
    switch state {
    case .idle:
      return false
    case .activating, .active, .ending:
      return true
    }
  }

  func start(handleName: String = "moto-cue") {
    dispatchPrecondition(condition: .onQueue(.main))
    guard state == .idle else {
      onFailed?("callkit_already_active")
      return
    }
    startInternal(handleName: handleName, didRetryAfterReset: false, audioRetryCount: 0)
  }

  private func startInternal(handleName: String, didRetryAfterReset: Bool, audioRetryCount: Int) {
    let uuid = UUID()
    state = .activating(uuid)
    lastCallUUID = uuid
    configureAudioAndRequestStart(uuid: uuid, handleName: handleName, didRetryAfterReset: didRetryAfterReset, audioRetryCount: audioRetryCount)
  }

  private func configureAudioAndRequestStart(
    uuid: UUID,
    handleName: String,
    didRetryAfterReset: Bool,
    audioRetryCount: Int
  ) {
    guard state == .activating(uuid) else { return }

    // Configure audio session BEFORE CallKit activates it.
    // Do NOT call setActive(true) manually; CallKit owns activation.
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
    } catch {
      if Self.isCannotInterruptOthers(error) && audioRetryCount < 2 {
        let retry = DispatchWorkItem { [weak self] in
          guard let self, self.state == .activating(uuid) else { return }
          self.pendingConfigRetry = nil
          self.configureAudioAndRequestStart(
            uuid: uuid,
            handleName: handleName,
            didRetryAfterReset: didRetryAfterReset,
            audioRetryCount: audioRetryCount + 1
          )
        }
        pendingConfigRetry?.cancel()
        pendingConfigRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: retry)
        return
      }
      state = .idle
      lastCallUUID = nil
      onFailed?("audio_config_failed:\(error.localizedDescription)")
      return
    }

    let handle = CXHandle(type: .generic, value: handleName)
    let startAction = CXStartCallAction(call: uuid, handle: handle)
    startAction.isVideo = false
    let transaction = CXTransaction(action: startAction)

    startActivationWatchdog(for: uuid)

    callController.request(transaction) { [weak self] error in
      DispatchQueue.main.async {
        guard let self else { return }
        if let error {
          guard self.matches(uuid) else { return }
          self.cancelActivationWatchdog()
          if Self.shouldRetryStartAfterError(error, alreadyRetried: didRetryAfterReset) {
            self.cleanupLeakedCallGroups(excluding: nil)
            self.forceReset()
            let retry = DispatchWorkItem { [weak self] in
              guard let self, self.state == .idle else { return }
              self.pendingStartRetry = nil
              self.startInternal(handleName: handleName, didRetryAfterReset: true, audioRetryCount: 0)
            }
            self.pendingStartRetry?.cancel()
            self.pendingStartRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: retry)
            return
          }
          self.state = .idle
          self.lastCallUUID = nil
          self.onFailed?("callkit_start_failed:\(error.localizedDescription)")
        }
      }
    }
  }

  private func cleanupLeakedCallGroups(excluding activeUUID: UUID?) {
    let knownIDs = Set(callController.callObserver.calls.map(\.uuid))
    var toEnd = knownIDs
    if let lastCallUUID { toEnd.insert(lastCallUUID) }
    if let activeUUID { toEnd.remove(activeUUID) }
    for id in toEnd {
      provider.reportCall(with: id, endedAt: Date(), reason: .failed)
    }
    lastCallUUID = nil
  }

  /// Terminates any orphaned CallKit call still tracked by callservicesd when local state is already `.idle`.
  func endOrphanedCallsIfNeeded() {
    dispatchPrecondition(condition: .onQueue(.main))
    let observed = callController.callObserver.calls.count
    guard Self.shouldTerminateOrphanedCalls(
      localStateIsIdle: state == .idle,
      observedCallCount: observed,
      hasLastCallUUID: lastCallUUID != nil
    ) else { return }
    cleanupLeakedCallGroups(excluding: nil)
  }

  func end() {
    dispatchPrecondition(condition: .onQueue(.main))
    cancelActivationWatchdog()
    cancelMaxCallTimer()
    pendingConfigRetry?.cancel()
    pendingConfigRetry = nil
    pendingStartRetry?.cancel()
    pendingStartRetry = nil

    let uuid: UUID
    switch state {
    case .idle:
      endOrphanedCallsIfNeeded()
      return
    case .activating(let id), .active(let id):
      uuid = id
      state = .ending(id)
    case .ending:
      return
    }

    startEndWatchdog(for: uuid)
    let endAction = CXEndCallAction(call: uuid)
    let transaction = CXTransaction(action: endAction)
    callController.request(transaction) { [weak self] error in
      DispatchQueue.main.async {
        guard let self else { return }
        if error != nil {
          // Ensure we never stay stuck even if CXEndCallAction fails.
          self.cancelEndWatchdog()
          self.provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
          if self.matches(uuid) {
            self.state = .idle
            self.lastCallUUID = nil
            self.onDidDeactivate?()
          }
        }
      }
    }
  }

  func forceReset() {
    dispatchPrecondition(condition: .onQueue(.main))
    cancelActivationWatchdog()
    cancelEndWatchdog()
    cancelMaxCallTimer()
    pendingConfigRetry?.cancel()
    pendingConfigRetry = nil
    pendingStartRetry?.cancel()
    pendingStartRetry = nil
    if case .activating(let id) = state {
      provider.reportCall(with: id, endedAt: Date(), reason: .failed)
    } else if case .active(let id) = state {
      provider.reportCall(with: id, endedAt: Date(), reason: .failed)
    } else if case .ending(let id) = state {
      provider.reportCall(with: id, endedAt: Date(), reason: .failed)
    } else if let lastCallUUID {
      provider.reportCall(with: lastCallUUID, endedAt: Date(), reason: .failed)
    }
    lastCallUUID = nil
    state = .idle
  }

  private func matches(_ uuid: UUID) -> Bool {
    switch state {
    case .activating(let id), .active(let id), .ending(let id):
      return id == uuid
    case .idle:
      return false
    }
  }

  private func startActivationWatchdog(for uuid: UUID) {
    cancelActivationWatchdog()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.state == .activating(uuid) else { return }
      // reportCall(.failed) terminates the CallKit call without enqueueing a
      // redundant CXEndCallAction that could race with a subsequent call.
      self.provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
      self.state = .idle
      if self.lastCallUUID == uuid {
        self.lastCallUUID = nil
      }
      self.onFailed?("callkit_activation_timeout")
    }
    activationTimer = work
    DispatchQueue.main.asyncAfter(deadline: .now() + activationTimeout, execute: work)
  }

  private func cancelActivationWatchdog() {
    activationTimer?.cancel()
    activationTimer = nil
  }

  private func startEndWatchdog(for uuid: UUID) {
    cancelEndWatchdog()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.state == .ending(uuid) else { return }
      // Force-terminate if callservicesd never delivers CXEndCallAction so CallKit cannot hang.
      self.provider.reportCall(with: uuid, endedAt: Date(), reason: .failed)
      self.state = .idle
      self.lastCallUUID = nil
      self.onDidDeactivate?()
    }
    endWatchdogTimer = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.endTimeout, execute: work)
  }

  private func cancelEndWatchdog() {
    endWatchdogTimer?.cancel()
    endWatchdogTimer = nil
  }

  /// Renews the stuck-call watchdog for another `maxCallDuration` when a new follow-up turn starts.
  func renewMaxCallTimer() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard case .active(let uuid) = state else { return }
    startMaxCallTimer(for: uuid)
  }

  private func startMaxCallTimer(for uuid: UUID) {
    cancelMaxCallTimer()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.state == .active(uuid) else { return }
      self.end()
    }
    maxCallTimer = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.maxCallDuration, execute: work)
  }

  private func cancelMaxCallTimer() {
    maxCallTimer?.cancel()
    maxCallTimer = nil
  }

  // MARK: - CXProviderDelegate

  func providerDidReset(_ provider: CXProvider) {
    DispatchQueue.main.async {
      self.cancelActivationWatchdog()
      self.cancelEndWatchdog()
      self.cancelMaxCallTimer()
      self.pendingConfigRetry?.cancel()
      self.pendingConfigRetry = nil
      self.pendingStartRetry?.cancel()
      self.pendingStartRetry = nil
      self.lastCallUUID = nil
      self.state = .idle
      self.onDidReset?()
    }
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    DispatchQueue.main.async {
      // Never report connecting/connected for a call that was already cancelled or superseded.
      guard case .activating(let expected) = self.state, expected == action.callUUID else {
        provider.reportCall(with: action.callUUID, endedAt: Date(), reason: .failed)
        action.fail()
        return
      }
      let now = Date()
      provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: now)
      provider.reportOutgoingCall(with: action.callUUID, connectedAt: now)
      action.fulfill()
    }
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    DispatchQueue.main.async {
      if self.matches(action.callUUID) {
        self.cancelActivationWatchdog()
        self.cancelEndWatchdog()
        self.cancelMaxCallTimer()
        self.state = .idle
        self.lastCallUUID = nil
        action.fulfill()
        self.onDidDeactivate?()
      } else {
        action.fulfill()
      }
    }
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    DispatchQueue.main.async {
      self.cancelActivationWatchdog()
      guard case .activating(let uuid) = self.state else {
        // Call was cancelled while activating — end immediately so we never leak HFP.
        self.end()
        return
      }
      self.state = .active(uuid)
      self.startMaxCallTimer(for: uuid)
      self.onDidActivate?(audioSession)
    }
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    DispatchQueue.main.async {
      self.cancelActivationWatchdog()
      self.cancelEndWatchdog()
      self.cancelMaxCallTimer()
      if self.state != .idle {
        self.state = .idle
        self.lastCallUUID = nil
        self.onDidDeactivate?()
      }
    }
  }
}
