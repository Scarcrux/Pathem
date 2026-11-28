// Central switch for "no-activate" automation runs (PATHEM_NO_ACTIVATE=1).
//
// The native UI suites normally take the key window and activate the app so real key dispatch and
// key-window behavior can be exercised. On a developer's own Mac that steals keyboard focus for the
// whole run. In no-activate mode every activation and key-window request in the launch path and the
// test harnesses goes through here and becomes `orderFrontRegardless` (on screen, never key, never
// active). Checks that genuinely need a key window are tagged vm-only and reported as SKIP.
//
// Release builds ignore the environment variable: `isNoActivate` is constant false there, so the
// shipped behavior is unchanged.
import AppKit

enum AutomationActivation {
    /// True only in DEBUG builds launched with PATHEM_NO_ACTIVATE=1.
    static var isNoActivate: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["PATHEM_NO_ACTIVATE"] == "1"
        #else
        return false
        #endif
    }

    /// Reason printed next to a skipped vm-only check.
    static let vmOnlyReason = "vm-only: needs key window"

    /// Replacement for `NSApp.activate(ignoringOtherApps:)`.
    @MainActor
    static func activate(_ app: NSApplication = NSApp) {
        guard !isNoActivate else { return }
        app.activate(ignoringOtherApps: true)
    }

    /// Replacement for `window.makeKeyAndOrderFront(_:)`.
    @MainActor
    static func present(_ window: NSWindow) {
        if isNoActivate {
            window.orderFrontRegardless()
        } else {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// RESULT line body with PASS, FAIL and SKIP counted separately. The SKIP count is always
    /// printed so a quiet run can never look like a full one.
    static func summary(pass: Int, fail: Int, skip: Int) -> String {
        "\(fail == 0 ? "PASS" : "FAIL") (pass=\(pass) fail=\(fail) skip=\(skip) total=\(pass + fail + skip))"
    }
}

extension NSWindow {
    /// `makeKeyAndOrderFront(nil)`, or `orderFrontRegardless()` in no-activate mode.
    @MainActor
    func presentForAutomation() { AutomationActivation.present(self) }
}

#if DEBUG
/// Launch-focus tracer (PATHEM_FOCUS_TRACE=1): one stderr line per stage with a wall-clock
/// timestamp, `NSApp.isActive` and the system's frontmost application, plus workspace and
/// application activation notifications, so the first moment Pathem becomes active or frontmost
/// can be matched to the code that ran just before it.
enum FocusTrace {
    static let enabled = ProcessInfo.processInfo.environment["PATHEM_FOCUS_TRACE"] == "1"
    nonisolated(unsafe) private static var observers: [NSObjectProtocol] = []

    @MainActor
    static func log(_ stage: String) {
        guard enabled else { return }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"
        let line = String(
            format: "FOCUSTRACE %.3f %@ isActive=%@ policy=%d front=%@\n",
            Date().timeIntervalSince1970, stage, NSApp.isActive ? "true" : "false",
            NSApp.activationPolicy().rawValue, front)
        FileHandle.standardError.write(Data(line.utf8))
    }

    @MainActor
    static func install() {
        guard enabled, observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
            ) { _ in MainActor.assumeIsolated { log("didBecomeActive") } })
        observers.append(
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) {
                _ in MainActor.assumeIsolated { log("windowDidBecomeKey") }
            })
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
            ) { note in
                let app =
                    note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let mine = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
                MainActor.assumeIsolated {
                    log("workspaceDidActivate(\(mine ? "pathem" : app?.localizedName ?? "?"))")
                }
            })
    }
}
#endif
