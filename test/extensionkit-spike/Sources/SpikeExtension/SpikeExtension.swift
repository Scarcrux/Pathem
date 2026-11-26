import Darwin
import ExtensionFoundation
import Foundation
import SpikeProtocol

@main
struct FixtureExtension: AppExtension {
    var configuration: Configuration { Configuration() }
}

struct Configuration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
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
        reply(challenge, getpid(), ordinary, protected)
    }
}
