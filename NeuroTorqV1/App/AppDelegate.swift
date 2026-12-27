import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    let restoredCentrals = launchOptions?[.bluetoothCentrals] as? [String]
    HondaBTUManager.shared.restoreIfEnabled(restoredCentrals)
    OBD2Manager.shared.restoreIfEnabled(restoredCentrals)
    return true
  }
}
