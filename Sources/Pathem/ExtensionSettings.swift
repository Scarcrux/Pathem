import Foundation
import PathemEngine

@MainActor
enum AppExtensions {
    /// Saved in-app switch. Default ON: extensions signed by Pathem's team connect without setup,
    /// third-party ones still wait for explicit approval (see `ExtensionPolicy`).
    static let defaultsKey = "pathem.extensionsEnabled"

    static var enabled: Bool {
        guard Bundle.main.bundleIdentifier == "com.scarcrux.pathem", !PathemApp.isAutomationLaunch
        else { return false }
        if ProcessInfo.processInfo.environment["PATHEM_ENABLE_EXTENSIONS"] == "1" { return true }
        return UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: defaultsKey)
    }
}
