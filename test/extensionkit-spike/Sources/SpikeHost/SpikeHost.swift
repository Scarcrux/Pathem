import AppKit
import Darwin
import ExtensionFoundation
import ExtensionKit
import SpikeProtocol

private func receipt(_ line: String) {
    print(line)
    fflush(nil)
}

@main
@MainActor
final class SpikeHost: NSObject, NSApplicationDelegate {
    private let mode: String
    private var window: NSWindow?

    private init(mode: String) { self.mode = mode }

    static func main() {
        let mode = CommandLine.arguments.dropFirst().first ?? "--manage"
        receipt(
            "START mode=\(mode) pid=\(getpid()) bundle=\(Bundle.main.bundleIdentifier ?? "missing")"
        )
        guard
            [
                "--manage", "--list", "--list-headless", "--availability", "--probe",
                "--host-control",
            ].contains(mode)
        else { exit(64) }
        if mode != "--manage" {
            DispatchQueue.global().asyncAfter(deadline: .now() + 25) {
                receipt("TIMEOUT mode=\(mode)")
                exit(124)
            }
        }

        let delegate = SpikeHost(mode: mode)
        if mode == "--list-headless" || mode == "--availability" || mode == "--host-control" {
            Task {
                await delegate.runProbe()
                exit(0)
            }
            dispatchMain()
        }
        delegate.runApplication()
    }

    private func runApplication() {
        let app = NSApplication.shared
        app.delegate = self
        app.setActivationPolicy(mode == "--manage" ? .regular : .accessory)
        receipt("APPKIT entering run loop")
        withExtendedLifetime(self) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        receipt("APPKIT didFinishLaunching")
        if mode == "--manage" {
            let browser = EXAppExtensionBrowserViewController()
            browser.preferredContentSize = NSSize(width: 560, height: 420)
            let window = NSWindow(contentViewController: browser)
            window.title = "Pathem ExtensionKit Spike"
            window.setContentSize(browser.preferredContentSize)
            window.makeKeyAndOrderFront(nil)
            self.window = window
            NSApp.activate(ignoringOtherApps: true)
            receipt("BROWSER shown size=\(window.contentView?.bounds.size ?? .zero)")
            Task { await reportAvailability(once: false) }
        } else {
            Task {
                await runProbe()
                exit(0)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func reportAvailability(once: Bool) async {
        receipt("AVAILABILITY subscribing")
        for await snapshot in AppExtensionIdentity.availabilityUpdates {
            receipt(
                "AVAILABILITY enabled=\(snapshot.enabledCount) disabled=\(snapshot.disabledCount) unapproved=\(snapshot.unapprovedCount)"
            )
            if once { return }
        }
        if once {
            receipt("AVAILABILITY ended without a snapshot")
            exit(3)
        }
    }

    private func runProbe() async {
        if mode == "--availability" {
            await reportAvailability(once: true)
            return
        }
        do {
            try await probe()
        } catch {
            receipt("ERROR mode=\(mode) \(error)")
            exit(7)
        }
    }

    private func probe() async throws {
        let fixture = NSHomeDirectory() + "/Library/Mail/PathemExtensionSpike.fixture"
        if mode == "--probe" || mode == "--host-control" {
            let status = openStatus(fixture)
            receipt("HOST errno=\(status)")
            if mode == "--host-control" { exit(status == 0 ? 0 : 1) }
            guard status == 0 else { exit(2) }
        }
        receipt("DISCOVERY subscribing point=\(pointID)")
        let sequence = try AppExtensionIdentity.matching(appExtensionPointIDs: pointID)
        receipt("DISCOVERY awaiting first snapshot")
        var identity: AppExtensionIdentity?
        for await identities in sequence {
            receipt("ENABLED \(identities.map(\.bundleIdentifier).sorted())")
            if mode.hasPrefix("--list") { return }
            if let match = identities.first(where: {
                $0.bundleIdentifier == extensionID && $0.extensionPointIdentifier == pointID
            }) {
                identity = match
                break
            }
        }
        guard let identity else {
            receipt("DISCOVERY ended without a matching identity")
            exit(3)
        }
        receipt("XPC creating extension process")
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

}
