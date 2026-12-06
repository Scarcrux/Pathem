import Foundation
import PathemEngine

@MainActor
enum AppExtensions {
    /// Saved in-app switch. Default ON: extensions signed by Pathem's team connect without setup,
    /// third-party ones still wait for explicit approval (see `ExtensionPolicy`).
    static let defaultsKey = "pathem.extensionsEnabled"

    private static var defaults: UserDefaults {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if ["settings", "first-party"].contains(
            environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] ?? ""),
            let suite = environment["PATHEM_EXTENSIONKIT_PERSISTENCE_SUITE"],
            suite.hasPrefix("pathem-settings-persistence-"),
            let isolated = UserDefaults(suiteName: suite)
        {
            return isolated
        }
        #endif
        return .standard
    }

    static var isAvailable: Bool {
        guard Bundle.main.bundleIdentifier == "com.scarcrux.pathem" else { return false }
        #if DEBUG
        if ["settings", "first-party"].contains(
            ProcessInfo.processInfo.environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] ?? "")
        {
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
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] == "settings",
            environment["PATHEM_EXTENSIONKIT_SETTINGS_INJECT"] == "ignore-saved-setting"
        {
            return true
        }
        #endif
        return defaults.object(forKey: defaultsKey) as? Bool ?? true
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
        defaults.set(on, forKey: defaultsKey)
    }

    #if DEBUG
    static func runPersistenceFixture(_ phase: String, suite: String) -> Bool {
        guard suite.hasPrefix("pathem-settings-persistence-") else { return false }
        switch phase {
        case "write-off":
            guard enabled else { return false }
            setEnabled(false)
            return !enabled
        case "read-off-write-on":
            guard !enabled else { return false }
            setEnabled(true)
            return enabled
        case "read-on":
            defer { defaults.removePersistentDomain(forName: suite) }
            return enabled
        default:
            return false
        }
    }
    #endif
}
