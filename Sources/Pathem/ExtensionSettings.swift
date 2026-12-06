import Foundation
import PathemEngine

@MainActor
enum AppExtensions {
    /// Saved in-app switch. Default ON: extensions signed by Pathem's team connect without setup,
    /// third-party ones still wait for explicit approval (see `ExtensionPolicy`).
    static let defaultsKey = "pathem.extensionsEnabled"

    static var isAvailable: Bool {
        guard Bundle.main.bundleIdentifier == "com.scarcrux.pathem" else { return false }
        #if DEBUG
        if ProcessInfo.processInfo.environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] == "settings" {
            return true  // This isolated probe exits before discovery or browser startup.
        }
        #endif
        return !PathemApp.isAutomationLaunch
    }

    static var isAvailableInSettings: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] == "settings",
            ProcessInfo.processInfo.environment["PATHEM_EXTENSIONKIT_SETTINGS_INJECT"]
                == "hide-when-off"
        {
            return enabled
        }
        #endif
        return isAvailable
    }

    static var enabled: Bool {
        guard isAvailable else { return false }
        if ProcessInfo.processInfo.environment["PATHEM_ENABLE_EXTENSIONS"] == "1" { return true }
        return UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    static func dispatchCommand(
        for bundleID: String, policy: ExtensionPolicy = .shared,
        send: (String?) async throws -> ExtensionKitProtocol.Reply
    ) async throws -> ExtensionKitProtocol.Reply? {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] == "settings",
            environment["PATHEM_EXTENSIONKIT_SETTINGS_INJECT"] == "ignore-approval"
        {
            return try await send(nil)
        }
        #endif
        guard enabled, case .connect(let requirement) = policy.decide(bundleID) else {
            return nil
        }
        return try await send(requirement)
    }

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: defaultsKey)
    }
}
