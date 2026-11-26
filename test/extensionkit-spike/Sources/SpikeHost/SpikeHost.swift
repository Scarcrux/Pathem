import AppKit
import Darwin
import ExtensionFoundation
import ExtensionKit
import SpikeProtocol

@main
struct SpikeHost {
    @MainActor static func main() async throws {
        let mode = CommandLine.arguments.dropFirst().first ?? "--manage"
        if mode == "--manage" {
            manage()
            return
        }
        guard mode == "--list" || mode == "--probe" || mode == "--host-control" else { exit(64) }
        alarm(25)
        let fixture = NSHomeDirectory() + "/Library/Mail/PathemExtensionSpike.fixture"
        if mode != "--list" {
            let status = openStatus(fixture)
            print("HOST errno=\(status)")
            fflush(nil)
            if mode == "--host-control" { exit(status == 0 ? 0 : 1) }
            guard status == 0 else { exit(2) }
        }
        var iterator = try AppExtensionIdentity.matching(appExtensionPointIDs: pointID)
            .makeAsyncIterator()
        guard let identities = await iterator.next() else { exit(3) }
        print("ENABLED \(identities.map(\.bundleIdentifier).sorted())")
        fflush(nil)
        if mode == "--list" { return }

        guard let identity = identities.first(where: { $0.bundleIdentifier == extensionID }) else {
            exit(4)
        }
        let process = try await AppExtensionProcess(
            configuration: .init(appExtensionIdentity: identity))
        defer { process.invalidate() }
        let connection = try process.makeXPCConnection()
        connection.remoteObjectInterface = NSXPCInterface(with: Probe.self)
        connection.resume()
        defer { connection.invalidate() }

        let challenge = UUID().uuidString
        let hostPID = getpid()
        let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
            print("XPC ERROR \(error.localizedDescription)")
            exit(5)
        }
        guard let probe = proxy as? Probe else { exit(5) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            probe.probe(challenge, fixture: fixture) { @Sendable echoed, pid, ordinary, denied in
                let distinct = pid > 0 && pid != hostPID
                print(
                    "ROUNDTRIP challengeMatch=\(echoed == challenge) hostPID=\(hostPID) extensionPID=\(pid)"
                )
                print("EXTENSION ordinaryErrno=\(ordinary) protectedErrno=\(denied)")
                guard echoed == challenge, distinct, ordinary == 0,
                    denied == EACCES || denied == EPERM
                else { exit(6) }
                print("RESULT: PASS")
                done.resume()
            }
        }
    }

    @MainActor private static func manage() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentViewController: EXAppExtensionBrowserViewController())
        window.title = "Pathem ExtensionKit Spike"
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        withExtendedLifetime(window) { app.run() }
    }

}
