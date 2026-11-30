#if DEBUG
import AppKit

/// Mission 53.36: repeat show() then an immediate performClose() with no injection, logging a
/// timeline for every cycle that leaves the popover open. See docs/CURSOR_CONFIRM_LIFECYCLE.md.
@MainActor
extension BrowserViewController {
    /// Returns (cycles, failures). A failure is a cycle where the popover was still present or
    /// the ask never resolved as Cancel within 3 seconds of `performClose`.
    func runCursorConfirmLoop(cycles: Int, anchorMode: String) -> (Int, Int) {
        var failures = 0
        let t0 = Date()
        func ms(_ d: Date = Date()) -> Int { Int(d.timeIntervalSince(t0) * 1000) }
        func pump(_ seconds: Double) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        for cycle in 0..<cycles {
            var resolved: Int?? = .none
            var timeline: [String] = []
            let startEvents = cursorConfirm.debugCloseEvents.count
            let before = cursorConfirm.debugPopover
            let askedAt = Date()
            Task { @MainActor in
                resolved = .some(
                    await cursorConfirm.ask(
                        message: "Loop \(cycle)", buttons: ["Continue", "Cancel"], over: view))
            }
            // Wait for show with no other work between observation and performClose.
            var shown = false
            let end = Date().addingTimeInterval(3)
            repeat {
                if let p = cursorConfirm.debugPopover, p !== before, p.isShown {
                    shown = true
                    break
                }
                pump(0.002)
            } while Date() < end
            guard shown, let popover = cursorConfirm.debugPopover else {
                failures += 1
                print("CCLOOP: FAIL cycle=\(cycle) never-shown")
                break
            }
            timeline.append("shown+\(ms() - ms(askedAt))ms")
            let windowKey = popover.contentViewController?.view.window?.isKeyWindow ?? false
            let appActive = NSApp.isActive
            popover.performClose(nil)
            timeline.append("performClose isShown=\(popover.isShown)")
            var cleared = false
            let closeEnd = Date().addingTimeInterval(3)
            repeat {
                if resolved != nil && cursorConfirm.debugPopover == nil {
                    cleared = true
                    break
                }
                pump(0.002)
            } while Date() < closeEnd
            if !cleared {
                failures += 1
                // Probe whether it is merely slow or genuinely stuck.
                let stuckShown = popover.isShown
                pump(0.1)
                timeline.append("late100ms isShown=\(popover.isShown)")
                let events = cursorConfirm.debugCloseEvents.dropFirst(startEvents).map {
                    ($0.current ? "current" : "stale")
                        + ($0.resolved ? "+resolved" : $0.pending ? "+pending-ignored" : "")
                }
                print(
                    "CCLOOP: FAIL cycle=\(cycle) timeline=\(timeline.joined(separator: " | ")) shownAt3s=\(stuckShown) pending=\(cursorConfirm.debugHasPendingContinuation) resolved=\(String(describing: resolved)) closeEvents=\(events) windowKey=\(windowKey) appActive=\(appActive) mode=\(anchorMode)"
                )
                // Clean up so the next cycle starts from a known state.
                popover.close()
                pump(0.2)
            } else if resolved != .some(nil) {
                failures += 1
                print(
                    "CCLOOP: FAIL cycle=\(cycle) resolved-not-cancel \(String(describing: resolved))"
                )
            }
            // Vary the gap before the next show (0, 5 ms, 50 ms) so timing relative to AppKit's
            // animation completion differs between cycles.
            pump([0, 0.005, 0.05][cycle % 3])
        }
        return (cycles, failures)
    }
}
#endif
