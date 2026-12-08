#if DEBUG
import AppKit
import Darwin
import ExtensionFoundation
import PathemEngine

/// Run only in the signed, disposable VM fixture. This invokes the same host transport
/// as the command registry with a fixed synthetic selection and no active browser.
@MainActor
enum ExtensionKitTransportProbe {
    static func handles(_ environment: [String: String]) -> Bool {
        ["1", "settings", "containment", "first-party", "third-party", "third-party-retained"]
            .contains(
                environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] ?? "")
    }

    static func run() -> Never {
        let app = NSApplication.shared
        if ProcessInfo.processInfo.environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"] == "settings" {
            app.setActivationPolicy(.prohibited)
            let environment = ProcessInfo.processInfo.environment
            if let phase = environment["PATHEM_EXTENSIONKIT_PERSISTENCE_PHASE"],
                let suite = environment["PATHEM_EXTENSIONKIT_PERSISTENCE_SUITE"]
            {
                let passed = AppExtensions.runPersistenceFixture(phase, suite: suite)
                print("RESULT: \(passed ? "PASS" : "FAIL") extension Settings persistence \(phase)")
                exit(passed ? 0 : 1)
            }
            let visible = SettingsWindowController.runExtensionVisibilityFixture()
            Task {
                let revocation = await probeCommandRevocation()
                let passed = visible && revocation
                print("RESULT: \(passed ? "PASS" : "FAIL") extension Settings and command approval")
                exit(passed ? 0 : 1)
            }
            app.run()
            exit(1)
        }
        app.setActivationPolicy(.accessory)
        DispatchQueue.global().asyncAfter(deadline: .now() + 35) {
            print("RESULT: FAIL discovery or transport deadline")
            exit(124)
        }
        Task {
            do {
                if ProcessInfo.processInfo.environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"]
                    == "containment"
                {
                    try await probeContainment()
                    print("RESULT: PASS signed extension crash containment")
                } else if ProcessInfo.processInfo.environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"]
                    == "first-party"
                {
                    try await probeFirstPartyDefault()
                    print("RESULT: PASS first-party default")
                } else {
                    try await probe()
                    print("RESULT: PASS signed ExtensionKit transport")
                }
                exit(0)
            } catch {
                print("RESULT: FAIL \(error)")
                exit(1)
            }
        }
        app.run()
        exit(1)
    }

    private enum FirstPartyProbeError: Error {
        case settingNotDefaultOn, missingApproval, missingTeamRequirement, invalidHandshake
    }

    private static func probeFirstPartyDefault() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["PATHEM_ENABLE_EXTENSIONS"] == nil, AppExtensions.enabled,
            let suite = environment["PATHEM_EXTENSIONKIT_PERSISTENCE_SUITE"],
            suite.hasPrefix("pathem-settings-persistence-"),
            let preferences = UserDefaults(suiteName: suite),
            preferences.object(forKey: AppExtensions.defaultsKey) == nil
        else { throw FirstPartyProbeError.settingNotDefaultOn }
        let bundleID = ExtensionKitHost.fileToolsID
        guard case .connect(let requirement?) = ExtensionPolicy.shared.decide(bundleID)
        else { throw FirstPartyProbeError.missingTeamRequirement }

        for await identities in try ExtensionKitHost.enabledExtensions() {
            let ids = Set(identities.map(\.bundleIdentifier)).sorted()
            print("EXTKIT LIST: \(ids.joined(separator: ", "))")
            guard let identity = identities.first(where: { $0.bundleIdentifier == bundleID })
            else { throw FirstPartyProbeError.missingApproval }
            if CommandLine.arguments.contains("--list") { return }
            let reply = try await ExtensionKitHost.invoke(
                .init(.hello), on: identity, requirement: requirement)
            guard case .hello = reply.result else { throw FirstPartyProbeError.invalidHandshake }
            ExtensionKitStatus.observe(ids)
            ExtensionKitStatus.report(bundleID, detail: L("ext.connected", "Connected"))
            if let output = environment["PATHEM_EXTENSIONKIT_SETTINGS_CAPTURE"] {
                try SettingsWindowController.captureExtensionsPane(to: URL(fileURLWithPath: output))
            }
            print("EXTKIT DEFAULT: on without override; File Tools signed hello accepted")
            return
        }
        throw FirstPartyProbeError.missingApproval
    }

    private static func probeCommandRevocation() async -> Bool {
        let suite = "pathem-revocation-\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { return false }
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = ExtensionPolicy(defaults: defaults)
        let bundleID = "org.example.approval-fixture"
        let preferences = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = preferences.volatileDomain(forName: domain)
        var arguments = saved
        arguments[AppExtensions.defaultsKey] = true
        preferences.removeVolatileDomain(forName: domain)
        preferences.setVolatileDomain(arguments, forName: domain)
        defer {
            preferences.removeVolatileDomain(forName: domain)
            preferences.setVolatileDomain(saved, forName: domain)
        }

        var sends = 0
        let invoke = {
            try await AppExtensions.dispatchCommand(for: bundleID, policy: policy) { _ in
                sends += 1
                return .init(requestID: UUID(), result: .command(.null))
            }
        }
        do {
            let before = try await invoke()
            policy.approve(bundleID, signingTeam: "ABCD012345")
            let approved = try await invoke()
            policy.revoke(bundleID)
            let after = try await invoke()
            let passed = before == nil && approved != nil && after == nil && sends == 1
            print("EXTKIT REVOCATION: delivered=\(sends) approved-only=\(passed)")
            return passed
        } catch {
            print("EXTKIT REVOCATION: \(error)")
            return false
        }
    }

    private enum ContainmentProbeError: Error {
        case missingSuite, missingIdentity, wrongFailure, exceededLimit, unhealthyAfterReenable
        case missingSettingsReason
    }

    private static func probeContainment() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let suite = environment["PATHEM_EXTENSIONKIT_CONTAINMENT_SUITE"],
            suite.hasPrefix("pathem-containment-"), let defaults = UserDefaults(suiteName: suite)
        else { throw ContainmentProbeError.missingSuite }
        defer { defaults.removePersistentDomain(forName: suite) }

        let firstPartyID = "com.scarcrux.pathem.transport-test.fixture"
        let thirdParty = environment["PATHEM_EXTENSIONKIT_CONTAINMENT_PEER"] == "third-party"
        let bundleID = thirdParty ? "org.example.pathem-sdk-qa.fixture" : firstPartyID
        let requirement: String? =
            thirdParty
            ? nil
            : "anchor apple generic and identifier \"\(bundleID)\" "
                + "and certificate leaf[subject.OU] = \"\(ExtensionPolicy.teamID)\""
        for await identities in try ExtensionKitHost.enabledExtensions() {
            guard let identity = identities.first(where: { $0.bundleIdentifier == bundleID })
            else { continue }
            if thirdParty {
                let team = try await ExtensionKitHost.discoverSigningTeam(for: identity)
                ExtensionPolicy.shared.approve(bundleID, signingTeam: team)
            }
            let hello = try await ExtensionKitHost.invoke(
                .init(.hello), on: identity, requirement: requirement)
            guard case .hello = hello.result else { throw ContainmentProbeError.wrongFailure }

            ExtensionKitStatus.observe([bundleID])
            ExtensionKitStatus.report(bundleID, detail: L("ext.connected", "Connected"))
            let settings = ExtensionKitSettings(frame: .zero)

            let crash = ExtensionKitProtocol.Request(
                .command(handler: "containment-crash", arguments: [:]))
            for attempt in 1...ExtensionPolicy.defaultThreshold {
                do {
                    _ = try await ExtensionKitHost.invoke(
                        crash, on: identity, requirement: requirement)
                    throw ContainmentProbeError.wrongFailure
                } catch let error as NSError
                    where error.domain == NSCocoaErrorDomain
                    && [
                        CocoaError.Code.xpcConnectionInterrupted.rawValue,
                        CocoaError.Code.xpcConnectionInvalid.rawValue,
                    ].contains(error.code)
                {
                    print("EXTKIT CONTAINMENT: interruption \(attempt), code=\(error.code)")
                }
            }
            do {
                _ = try await ExtensionKitHost.invoke(
                    .init(.hello), on: identity, requirement: requirement)
                throw ContainmentProbeError.exceededLimit
            } catch ExtensionKitHost.HostError.disabledByContainment {
                print("EXTKIT CONTAINMENT: fourth exchange blocked")
            }
            guard let reason = ExtensionPolicy.shared.disabledReason(bundleID) else {
                throw ContainmentProbeError.missingSettingsReason
            }
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(2)
            while !containsContainmentReason(in: settings, reason: reason) {
                guard clock.now < deadline else {
                    throw ContainmentProbeError.missingSettingsReason
                }
                try await clock.sleep(for: .milliseconds(20))
            }
            print("EXTKIT CONTAINMENT: mounted Settings shows the recorded reason")
            if thirdParty {
                guard
                    let healthyPeer = identities.first(where: {
                        $0.bundleIdentifier == firstPartyID
                    })
                else { throw ContainmentProbeError.missingIdentity }
                let healthyReply = try await ExtensionKitHost.invoke(.init(.hello), on: healthyPeer)
                guard case .hello = healthyReply.result else {
                    throw ContainmentProbeError.wrongFailure
                }
                print("EXTKIT CONTAINMENT: independent enabled peer remained responsive")
            }
            ExtensionPolicy.shared.reenable(bundleID)
            let recovered = try await ExtensionKitHost.invoke(
                .init(.hello), on: identity, requirement: requirement)
            guard case .hello = recovered.result else {
                throw ContainmentProbeError.unhealthyAfterReenable
            }
            print("EXTKIT CONTAINMENT: hello after re-enable")
            return
        }
        throw ContainmentProbeError.missingIdentity
    }

    private static func containsContainmentReason(in view: NSView, reason: String) -> Bool {
        if let label = view as? NSTextField, label.stringValue.contains(reason) { return true }
        return view.subviews.contains { containsContainmentReason(in: $0, reason: reason) }
    }

    /// Signed File Tools check: handshake, markdown, dimensions and SHA-256 through the
    /// requireFileTools path, plus a control that a mismatched peer is refused.
    static func runFileTools(fixtures: URL) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DispatchQueue.global().asyncAfter(deadline: .now() + 35) {
            print("RESULT: FAIL discovery or transport deadline")
            exit(124)
        }
        Task {
            do {
                try await fileTools(fixtures: fixtures)
                print("RESULT: PASS signed File Tools transport")
                exit(0)
            } catch {
                print("RESULT: FAIL \(error)")
                exit(1)
            }
        }
        app.run()
        exit(1)
    }

    private static func fileTools(fixtures: URL) async throws {
        let text = fixtures.appendingPathComponent("sha256.txt")
        let png = fixtures.appendingPathComponent("dimensions-3x2.png")
        let link = fixtures.appendingPathComponent("unavailable-link")
        for await identities in try ExtensionKitHost.enabledExtensions() {
            print("EXTKIT: enabled \(identities.map(\.bundleIdentifier))")
            // Negative control: a real peer that does not satisfy the File Tools requirement.
            if let other = identities.first(where: {
                $0.bundleIdentifier != ExtensionKitHost.fileToolsID
            }) {
                do {
                    _ = try await ExtensionKitHost.invoke(
                        .init(.hello), on: other, requirement: ExtensionKitHost.fileToolsRequirement
                    )
                    throw ProbeError.mismatchedPeerAccepted
                } catch let failure as PeerCodeSigning.Failure {
                    print("EXTKIT: mismatched peer \(other.bundleIdentifier) refused: \(failure)")
                }
            } else {
                print("EXTKIT: SKIP negative control, no second enabled extension")
            }
            guard
                let identity = identities.first(where: {
                    $0.bundleIdentifier == ExtensionKitHost.fileToolsID
                })
            else { continue }
            let hello = try await ExtensionKitHost.invoke(
                .init(.hello), on: identity, requirement: ExtensionKitHost.fileToolsRequirement)
            guard case .hello(let contributions) = hello.result else { throw ProbeError.handshake }
            print("EXTKIT: File Tools handshake accepted")
            let sha = try await ExtensionKitHost.fileToolsColumn(
                "sha256", on: identity, urls: [text, link])
            print("EXTKIT: sha256 \(sha)")
            guard
                sha.first?.stringValue
                    == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            else { throw ProbeError.invalidTransportReply(.column(sha)) }
            let dims = try await ExtensionKitHost.fileToolsColumn(
                "dimensions", on: identity, urls: [png])
            print("EXTKIT: dimensions \(dims)")
            guard dims.first?.stringValue == "3 × 2" else {
                throw ProbeError.invalidTransportReply(.column(dims))
            }
            let md = try await ExtensionKitHost.invoke(
                .init(
                    .command(
                        handler: "markdown",
                        arguments: ["urls": .array([.string(text.absoluteString)])])),
                on: identity, selectedFiles: [text],
                requirement: ExtensionKitHost.fileToolsRequirement)
            print("EXTKIT: markdown \(md.result)")
            guard case .command(let value) = md.result,
                value.stringValue == "[sha256.txt](<\(text.absoluteString)>)"
            else { throw ProbeError.invalidTransportReply(md.result) }
            if ProcessInfo.processInfo.environment["PATHEM_FILETOOLS_SURFACES"] == "1" {
                let unavailable = L("info.unavailable", "unavailable")
                let single = BrowserViewController.describeFileToolsDimensions(
                    .array(dims), selection: [png])
                let mixed = BrowserViewController.describeFileToolsDimensions(
                    .array(dims + [.null]), selection: [png, text])
                guard single == "3 × 2",
                    mixed == "dimensions-3x2.png: 3 × 2\nsha256.txt: \(unavailable)"
                else { throw ProbeError.fileToolsDimensionsDisplay }
                print("EXTKIT: PASS Image Dimensions display for single and mixed selections")
                try checkFileToolsMenu(contributions, identity: identity, selected: text)
                try BrowserViewController.checkFileToolsCommandRegistration(
                    contributions.commands, from: identity, folder: fixtures)
                defer { ExtrasContributions.update(nil) }
                ExtrasContributions.update(identity, contributions)
                try await ExtrasListAcceptanceProbe.run(in: fixtures)
            }
            return
        }
        throw ProbeError.missingIdentity
    }

    private static func checkFileToolsMenu(
        _ contributions: ExtensionKitProtocol.Contributions, identity: AppExtensionIdentity,
        selected: URL
    ) throws {
        let controller = FileContextMenuController()
        controller.selectedURLs = { [selected] }
        let handlers: Set<String> = ["markdown", "dimensions", "editor"]
        let commands = contributions.commands.filter { handlers.contains($0.handler) }
        guard Set(commands.map(\.handler)) == handlers else { throw ProbeError.handshake }
        let expectedIDs = Set(commands.map(\.id))
        func installedIDs() -> Set<String> {
            controller.menuNeedsUpdate(controller.menu)
            return Set(controller.menu.items.compactMap { $0.representedObject as? String })
                .intersection(expectedIDs)
        }

        defer { ExtrasContributions.update(nil) }
        ExtrasContributions.update(identity, contributions)
        guard installedIDs() == expectedIDs else { throw ProbeError.fileToolsMenu }
        controller.selectedURLs = { [] }
        guard installedIDs().isEmpty else { throw ProbeError.fileToolsMenu }
        controller.selectedURLs = { [selected] }
        var omittedPlacement = contributions
        omittedPlacement.menuItems = []
        ExtrasContributions.update(identity, omittedPlacement)
        guard installedIDs().isEmpty else { throw ProbeError.fileToolsMenu }
        print(
            "EXTKIT: PASS File Tools context-menu population, empty selection and placement control"
        )
    }

    private static func probe() async throws {
        let protectedDirectory = NSHomeDirectory() + "/Library/Mail"
        let protected = protectedDirectory + "/PathemExtensionSpike.fixture"
        // This probe runs only in the disposable VM. Never replace an existing fixture.
        let createdDirectory = mkdir(protectedDirectory, 0o700) == 0
        defer { if createdDirectory { _ = rmdir(protectedDirectory) } }
        let fixture = open(
            protected, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        let createdFixture = fixture >= 0
        if createdFixture {
            close(fixture)
        } else if errno != EEXIST {
            throw ProbeError.fixtureCreation(errno)
        }
        defer { if createdFixture { _ = unlink(protected) } }

        let fd = open(protected, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ProbeError.hostOpen(errno) }
        close(fd)
        print("EXTKIT: host fixture opened")
        guard let local = ConfigStore.url("extensionkit-selected.txt") else {
            throw ProbeError.invalidSelection
        }

        let environment = ProcessInfo.processInfo.environment
        let mode = environment["PATHEM_EXTENSIONKIT_TRANSPORT_TEST"]
        let testsApprovalMutations = mode == "third-party"
        let thirdParty = testsApprovalMutations || mode == "third-party-retained"
        let expectedID =
            thirdParty
            ? "org.example.pathem-sdk-qa.fixture" : "com.scarcrux.pathem.transport-test.fixture"
        var isolatedDefaults: (UserDefaults, String)?
        if testsApprovalMutations {
            guard let suite = environment["PATHEM_EXTENSIONKIT_THIRD_PARTY_SUITE"],
                suite.hasPrefix("pathem-third-party-"),
                let defaults = UserDefaults(suiteName: suite)
            else { throw ProbeError.missingThirdPartySuite }
            isolatedDefaults = (defaults, suite)
        }
        defer {
            if let (defaults, suite) = isolatedDefaults {
                defaults.removePersistentDomain(forName: suite)
            }
        }
        for await identities in try ExtensionKitHost.enabledExtensions() {
            guard let identity = identities.first(where: { $0.bundleIdentifier == expectedID })
            else { continue }
            print("EXTKIT: enabled \(identity.bundleIdentifier)")
            if testsApprovalMutations {
                try await requireUnapprovedRefusal(identity)
                let team = try await ExtensionKitHost.discoverSigningTeam(for: identity)
                ExtensionPolicy.shared.approve(expectedID, signingTeam: team)
                print("EXTKIT: verified signed sandboxed peer and recorded pin")
            }
            let hello = try await ExtensionKitHost.invoke(.init(.hello), on: identity)
            guard case .hello(let contributions) = hello.result,
                contributions.commands.contains(where: { $0.handler == "transport" })
            else { throw ProbeError.handshake }
            print("EXTKIT: handshake accepted")

            let operation = ExtensionKitProtocol.Operation.command(
                handler: "transport", arguments: [:])
            let control = try await ExtensionKitHost.invoke(.init(operation), on: identity)
            guard case .failure(let failure) = control.result, failure.code == "missing_input"
            else { throw ProbeError.missingInputControl }
            print("EXTKIT: no-selection control refused with missing_input")

            let reply = try await ExtensionKitHost.invoke(
                .init(operation), on: identity, selectedFiles: [local])
            guard case .command(.object(let result)) = reply.result,
                result["selectedFixtureMatches"]?.boolValue == true,
                let pid = result["pid"]?.doubleValue, pid > 0, pid != Double(getpid()),
                let denied = result["protectedErrno"]?.doubleValue,
                denied == Double(EPERM) || (!thirdParty && denied == Double(EACCES))
            else { throw ProbeError.invalidTransportReply(reply.result) }
            print(
                "EXTKIT: selected fixture matched, host PID \(getpid()), extension PID \(pid), protected errno \(denied)"
            )
            if testsApprovalMutations {
                // This suite owns the approval. Keep the live peer and identifier constant
                // while substituting an unrelated team in the persisted pin.
                ExtensionPolicy.shared.approve(expectedID, signingTeam: "ZZZZZZZZZZ")
                do {
                    _ = try await ExtensionKitHost.invoke(
                        .init(operation), on: identity, selectedFiles: [local])
                    throw ProbeError.mismatchedPeerAccepted
                } catch PeerCodeSigning.Failure.requirementNotMet {
                    print("EXTKIT: live wrong-team pin refused before selected-file dispatch")
                }
                ExtensionPolicy.shared.revoke(expectedID)
                try await requireUnapprovedRefusal(identity)
                print("EXTKIT: revoked peer refused")
            }
            return
        }
        throw ProbeError.missingIdentity
    }

    private static func requireUnapprovedRefusal(_ identity: AppExtensionIdentity) async throws {
        do {
            _ = try await ExtensionKitHost.invoke(.init(.hello), on: identity)
            throw ProbeError.unapprovedPeerAccepted
        } catch ExtensionKitHost.HostError.thirdPartyApprovalRequired {
            print("EXTKIT: unapproved peer refused before invocation")
        }
    }

    private enum ProbeError: Error {
        case fixtureCreation(Int32)
        case hostOpen(Int32)
        case invalidSelection
        case handshake
        case missingInputControl
        case invalidTransportReply(ExtensionKitProtocol.Result)
        case missingIdentity
        case missingThirdPartySuite
        case unapprovedPeerAccepted
        case fileToolsDimensionsDisplay
        case fileToolsMenu
        case mismatchedPeerAccepted
    }
}
#endif
