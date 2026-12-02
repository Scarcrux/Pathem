import Foundation

@MainActor
enum AppExtensions {
    static var enabled: Bool {
        Bundle.main.bundleIdentifier == "com.scarcrux.pathem"
            && !PathemApp.isAutomationLaunch
            && ProcessInfo.processInfo.environment["PATHEM_ENABLE_EXTENSIONS"] == "1"
    }
}
