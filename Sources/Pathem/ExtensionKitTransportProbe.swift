#if DEBUG
import AppKit
import Darwin
import ExtensionFoundation
import PathemEngine

/// Run only in the signed, disposable VM fixture. This invokes the same host transport
/// as the command registry with a fixed synthetic selection and no active browser.
@MainActor
enum ExtensionKitTransportProbe {
    static func run() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        DispatchQueue.global().asyncAfter(deadline: .now() + 35) {
            print("RESULT: FAIL discovery or transport deadline")
            exit(124)
        }
        Task {
            do {
                try await probe()
                print("RESULT: PASS signed ExtensionKit transport")
                exit(0)
            } catch {
                print("RESULT: FAIL \(error)")
                exit(1)
            }
        }
        app.run()
        exit(1)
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

        let expectedID = "com.scarcrux.pathem.transport-test.fixture"
        for await identities in try ExtensionKitHost.enabledExtensions() {
            guard let identity = identities.first(where: { $0.bundleIdentifier == expectedID })
            else { continue }
            print("EXTKIT: enabled \(identity.bundleIdentifier)")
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
                denied == Double(EPERM) || denied == Double(EACCES)
            else { throw ProbeError.invalidTransportReply(reply.result) }
            print(
                "EXTKIT: selected fixture matched, host PID \(getpid()), extension PID \(pid), protected errno \(denied)"
            )
            return
        }
        throw ProbeError.missingIdentity
    }

    private enum ProbeError: Error {
        case fixtureCreation(Int32)
        case hostOpen(Int32)
        case invalidSelection
        case handshake
        case missingInputControl
        case invalidTransportReply(ExtensionKitProtocol.Result)
        case missingIdentity
    }
}
#endif
