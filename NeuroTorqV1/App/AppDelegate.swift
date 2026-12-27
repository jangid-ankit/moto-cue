import UIKit

enum OrientationLock {
  @MainActor
  static func lockLandscape() {
    apply(mask: .landscape, request: .landscape)
  }

  @MainActor
  static func unlockToPortrait() {
    apply(mask: .allButUpsideDown, request: .portrait)
  }

  @MainActor
  private static func apply(mask: UIInterfaceOrientationMask, request: UIInterfaceOrientationMask) {
    AppDelegate.orientationMask = mask
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let activeScenes = scenes.filter { $0.activationState == .foregroundActive }
    let targetScenes = activeScenes.isEmpty ? scenes : activeScenes

    for scene in targetScenes {
      for window in scene.windows {
        var vc = window.rootViewController
        while let current = vc {
          current.setNeedsUpdateOfSupportedInterfaceOrientations()
          vc = current.presentedViewController
        }
      }
      scene.requestGeometryUpdate(.iOS(interfaceOrientations: request)) { _ in }
    }
  }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
  static var orientationMask: UIInterfaceOrientationMask = .allButUpsideDown

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    let restoredCentrals = launchOptions?[.bluetoothCentrals] as? [String]
    HondaBTUManager.shared.restoreIfEnabled(restoredCentrals)
    OBD2Manager.shared.restoreIfEnabled(restoredCentrals)
    return true
  }

  func application(
    _ application: UIApplication,
    supportedInterfaceOrientationsFor window: UIWindow?
  ) -> UIInterfaceOrientationMask {
    Self.orientationMask
  }
}
