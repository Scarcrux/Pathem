import Foundation
import Testing

/// Detects an outer sandbox (an agent chat's Seatbelt profile) the same way
/// scripts/swiftpm_sandbox_flag.sh does: a nested sandbox_apply is refused.
///
/// Inside that sandbox the Trash, process listing and hdiutil are blocked, so a
/// few host tests cannot run there. They are skipped with a stated reason (never
/// reported as passing) and run everywhere else. `make ci`, the release gate,
/// refuses to run inside an outer sandbox, so a release run can never skip them.
enum OuterSandbox {
    static let detected: Bool = {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        probe.arguments = ["-p", "(version 1)(allow default)", "/usr/bin/true"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        do {
            try probe.run()
            probe.waitUntilExit()
            return probe.terminationStatus != 0
        } catch {
            return true
        }
    }()

    /// Skip this test only inside an outer sandbox that blocks `resource`.
    static func blocks(_ resource: String) -> ConditionTrait {
        .disabled(
            if: detected,
            "skipped inside an outer sandbox, which blocks \(resource); runs in the release gate")
    }
}
