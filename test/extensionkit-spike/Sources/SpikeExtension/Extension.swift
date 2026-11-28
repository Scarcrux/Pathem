import Darwin
import ExtensionFoundation
import Foundation
import OSLog
import SpikeProtocol

@main
struct FixtureExtension: AppExtension {
    init() { extensionReceipt("INIT pid=\(getpid())") }

    var configuration: Configuration { Configuration() }
}

struct Configuration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        extensionReceipt("ACCEPT pid=\(getpid())")
        connection.exportedInterface = NSXPCInterface(with: Probe.self)
        connection.exportedObject = Service()
        connection.resume()
        return true
    }
}

final class Service: NSObject, Probe {
    func probe(
        _ challenge: String, fixture: String, reply: @escaping (String, Int32, Int32, Int32) -> Void
    ) {
        extensionReceipt("REQUEST pid=\(getpid())")
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ordinary: Int32
        do {
            try Data([0]).write(to: local)
            ordinary = openStatus(local.path)
            try FileManager.default.removeItem(at: local)
        } catch {
            reply(challenge, getpid(), EIO, EINVAL)
            return
        }

        // Accept only the disposable VM fixture, never an arbitrary document path.
        let expected = "/Library/Mail/PathemExtensionSpike.fixture"
        let target = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) + expected }
        let protected = fixture == target ? openStatus(fixture) : EINVAL
        extensionReceipt("REPLY ordinary=\(ordinary) protected=\(protected)")
        reply(challenge, getpid(), ordinary, protected)
    }
}

private let log = Logger(
    subsystem: "com.scarcrux.pathem.extensionkit-spike.ext", category: "lifecycle")

/// Appends one line to a file in the extension's sandbox container temp directory
/// and mirrors it to os_log, so a failed launch explains itself.
func extensionReceipt(_ line: String) {
    log.notice("\(line, privacy: .public)")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
        "extension-receipts.log")
    let stamped = "\(Date().timeIntervalSince1970) \(line)\n"
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(Data(stamped.utf8))
        try? handle.close()
    } else {
        try? Data(stamped.utf8).write(to: url)
    }
}
