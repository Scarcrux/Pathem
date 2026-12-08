import Foundation
import Testing

@testable import PathemEngine

struct ExtensionPolicyTests {
    private struct Crash: Error {}

    private func makePolicy(
        threshold: Int = 3, suite: String = "pathem-policy-\(UUID().uuidString)"
    ) -> (ExtensionPolicy, UserDefaults, () -> Void) {
        let defaults = UserDefaults(suiteName: suite)!
        let policy = ExtensionPolicy(defaults: defaults, threshold: threshold)
        return (policy, defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    @Test func firstPartyIsPinnedToTheTeamAndThirdPartyIsNot() {
        #expect(
            ExtensionPolicy.requirement(for: ExtensionKitHost.fileToolsID)
                == ExtensionKitHost.fileToolsRequirement)
        let other = ExtensionPolicy.requirement(for: "com.scarcrux.pathem.other")
        #expect(other?.contains("K466Z7J2AS") == true)
        #expect(PeerCodeSigning.isValid(requirement: other ?? ""))
        #expect(ExtensionPolicy.requirement(for: "com.example.thirdparty") == nil)
        // A look-alike prefix without the dot boundary is not first party.
        #expect(ExtensionPolicy.requirement(for: "com.scarcrux.pathemx.fake") == nil)
    }

    @Test func firstPartyConnectsByDefaultAndThirdPartyNeedsApproval() {
        let (policy, _, cleanup) = makePolicy()
        defer { cleanup() }
        #expect(
            policy.decide(ExtensionKitHost.fileToolsID)
                == .connect(requirement: ExtensionKitHost.fileToolsRequirement))
        #expect(policy.decide("com.example.thirdparty") == .needsApproval)
        policy.approve("com.example.thirdparty", signingTeam: "ABCD012345")
        #expect(
            policy.decide("com.example.thirdparty")
                == .connect(
                    requirement: PeerCodeSigning.thirdPartyRequirement(
                        bundleID: "com.example.thirdparty", teamID: "ABCD012345")))
        policy.revoke("com.example.thirdparty")
        #expect(policy.decide("com.example.thirdparty") == .needsApproval)
    }

    @Test func sandboxEntitlementMustBeBooleanTrue() {
        let key = "com.apple.security.app-sandbox"
        #expect(PeerCodeSigning.hasEnabledSandbox([key: true]))
        #expect(!PeerCodeSigning.hasEnabledSandbox([key: false]))
        #expect(!PeerCodeSigning.hasEnabledSandbox([key: 1]))
        #expect(!PeerCodeSigning.hasEnabledSandbox([key: "true"]))
        #expect(!PeerCodeSigning.hasEnabledSandbox([:]))
        #expect(!PeerCodeSigning.hasEnabledSandbox(nil))
    }

    @Test func thirdPartyPinRequiresAnExactTeamAndSandboxedIdentifier() throws {
        let pin = try #require(
            PeerCodeSigning.thirdPartyRequirement(
                bundleID: "com.example.thirdparty", teamID: "ABCD012345"))
        #expect(PeerCodeSigning.isValid(requirement: pin))
        #expect(pin.contains("com.apple.security.app-sandbox"))
        #expect(
            PeerCodeSigning.thirdPartyRequirement(bundleID: "bad id", teamID: "ABCD012345") == nil)
        #expect(
            PeerCodeSigning.thirdPartyRequirement(bundleID: "com.example.thirdparty", teamID: "*")
                == nil)
    }

    @Test func legacyBundleOnlyApprovalDoesNotAuthorizeAThirdPartyPeer() {
        let (policy, defaults, cleanup) = makePolicy()
        defer { cleanup() }
        let id = "com.example.replacement-fixture"
        defaults.set([id], forKey: "pathem.extensions.approvedThirdParty")
        #expect(policy.decide(id) == .needsApproval)
    }

    @Test func transportRequiresTheApprovedPinEvenWithoutUIApprovalChecks() throws {
        let (policy, _, cleanup) = makePolicy()
        defer { cleanup() }
        let id = "com.example.thirdparty"
        #expect(throws: ExtensionKitHost.HostError.thirdPartyApprovalRequired) {
            try ExtensionKitHost.invocationRequirement(for: id, requested: nil, policy: policy)
        }
        policy.approve(id, signingTeam: "ABCD012345")
        let pin = try ExtensionKitHost.invocationRequirement(
            for: id, requested: nil, policy: policy)
        #expect(pin == PeerCodeSigning.thirdPartyRequirement(bundleID: id, teamID: "ABCD012345"))
        #expect(throws: ExtensionKitHost.HostError.thirdPartyApprovalRequired) {
            try ExtensionKitHost.invocationRequirement(
                for: id, requested: "anchor apple generic", policy: policy)
        }
        policy.revoke(id)
        #expect(throws: ExtensionKitHost.HostError.thirdPartyApprovalRequired) {
            try ExtensionKitHost.invocationRequirement(for: id, requested: pin, policy: policy)
        }
    }

    @Test func transportReportsWhyAnApprovedThirdPartyPeerWasDisabled() throws {
        let (policy, _, cleanup) = makePolicy()
        defer { cleanup() }
        let id = "com.example.thirdparty"
        policy.approve(id, signingTeam: "ABCD012345")
        for _ in 0..<ExtensionPolicy.defaultThreshold {
            policy.recordFailure(id, because: "extension crashed")
        }
        let reason = try #require(policy.disabledReason(id))
        #expect(throws: ExtensionKitHost.HostError.disabledByContainment(reason)) {
            try ExtensionKitHost.invocationRequirement(for: id, requested: nil, policy: policy)
        }
    }

    @Test func repeatedFailuresDisableTheExtensionAndStopCallingIt() async {
        let (policy, _, cleanup) = makePolicy()
        defer { cleanup() }
        let id = ExtensionKitHost.fileToolsID
        var calls = 0
        for _ in 0..<3 {
            await #expect(throws: Crash.self) {
                try await policy.guarded(id) {
                    calls += 1
                    throw Crash()
                }
            }
        }
        #expect(calls == 3)
        guard case .disabled(let reason) = policy.decide(id) else {
            Issue.record("expected disabled, got \(policy.decide(id))")
            return
        }
        #expect(reason.contains("3"))
        await #expect(throws: ExtensionKitHost.HostError.self) {
            try await policy.guarded(id) { calls += 1 }
        }
        #expect(calls == 3, "a contained extension must not be launched again")
        policy.reenable(id)
        #expect(policy.decide(id) != .disabled(reason: reason))
    }

    @Test func aSuccessResetsTheFailureCountSoOnlyRepeatedCrashesDisable() async throws {
        let (policy, _, cleanup) = makePolicy()
        defer { cleanup() }
        let id = "com.example.thirdparty"
        policy.approve(id, signingTeam: "ABCD012345")
        for _ in 0..<2 { _ = try? await policy.guarded(id) { throw Crash() } }
        try await policy.guarded(id) {}
        for _ in 0..<2 { _ = try? await policy.guarded(id) { throw Crash() } }
        #expect(
            policy.decide(id)
                == .connect(
                    requirement: PeerCodeSigning.thirdPartyRequirement(
                        bundleID: "com.example.thirdparty", teamID: "ABCD012345")))
    }

    @Test func cancellationIsNotAFailure() async {
        let (policy, _, cleanup) = makePolicy(threshold: 1)
        defer { cleanup() }
        let id = "com.example.thirdparty"
        policy.approve(id, signingTeam: "ABCD012345")
        _ = try? await policy.guarded(id) { throw CancellationError() }
        #expect(
            policy.decide(id)
                == .connect(
                    requirement: PeerCodeSigning.thirdPartyRequirement(
                        bundleID: "com.example.thirdparty", teamID: "ABCD012345")))
    }

    @Test func anAttemptThatNeverFinishedCountsAsAHostCrashOnTheNextLaunch() {
        let suite = "pathem-policy-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = ExtensionKitHost.fileToolsID
        // Three launches each die inside the extension exchange (the host process is gone).
        for _ in 0..<3 {
            let launch = ExtensionPolicy(defaults: defaults, threshold: 3)
            launch.recoverInterruptedAttempts()
            if case .disabled = launch.decide(id) { break }
            launch.beginAttempt(id)
        }
        let next = ExtensionPolicy(defaults: defaults, threshold: 3)
        next.recoverInterruptedAttempts()
        guard case .disabled(let reason) = next.decide(id) else {
            Issue.record("a crash loop must end with the extension disabled")
            return
        }
        #expect(reason.contains("crash"))
    }

    @Test func recoveryLeavesAnExchangeOwnedByTheCurrentProcessAlone() {
        let (policy, defaults, cleanup) = makePolicy(threshold: 1)
        defer { cleanup() }
        let id = ExtensionKitHost.fileToolsID
        policy.beginAttempt(id)
        policy.recoverInterruptedAttempts()
        #expect(policy.disabledReason(id) == nil)

        let restarted = ExtensionPolicy(defaults: defaults, threshold: 1)
        restarted.recoverInterruptedAttempts()
        #expect(restarted.disabledReason(id)?.contains("crash") == true)
    }

    @Test func disabledStateSurvivesARestart() async {
        let suite = "pathem-policy-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = ExtensionKitHost.fileToolsID
        let first = ExtensionPolicy(defaults: defaults, threshold: 1)
        _ = try? await first.guarded(id) { throw Crash() }
        let second = ExtensionPolicy(defaults: defaults, threshold: 1)
        if case .disabled = second.decide(id) {} else { Issue.record("not persisted") }
    }
}
