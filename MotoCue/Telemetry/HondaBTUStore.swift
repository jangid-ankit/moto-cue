import Foundation

@MainActor
final class HondaBTUStore: ObservableObject {
  @Published private(set) var snapshot: HondaBTUSnapshot

  /// Callback fired when a valid short ENT tap occurs (wired by RideVoiceCoordinator).
  var onShortEntTap: (() -> Void)?
  /// Callback fired on every Honda state transition (used to handle disconnect / auto-rearm).
  var onStateTransition: ((HondaBTUSnapshot) -> Void)?

  private let manager: HondaBTUManager

  init(manager: HondaBTUManager = .shared) {
    self.manager = manager
    self.snapshot = manager.typedSnapshot

    manager.onStateChange = { [weak self] next in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.snapshot = next
        self.onStateTransition?(next)
      }
    }
    manager.onShortEntTap = { [weak self] in
      Task { @MainActor [weak self] in
        self?.onShortEntTap?()
      }
    }
  }

  func setEnabled(_ enabled: Bool) {
    manager.setEnabled(enabled)
  }

  func setAllowTap(_ allow: Bool) {
    manager.setAllowTap(allow)
  }

  func setAutoRequestPhoneMode(_ autoRequest: Bool) {
    manager.setAutoRequestPhoneMode(autoRequest)
  }

  func requestPhoneMode() {
    manager.requestPhoneMode(autoReconnect: false)
  }

  func setRideArmed(_ armed: Bool) {
    manager.setRideArmed(armed)
  }

  func simulateEntShortTap() {
    manager.triggerVoice()
  }
}
