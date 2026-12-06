import Darwin
import ExtensionFoundation
import Foundation
import PathemEngine

@main
struct TransportFixture: AppExtension {
    var configuration: Configuration { Configuration() }
}

struct Configuration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = ExtensionKitHost.makeInterface()
        connection.exportedObject = FixtureService()
        connection.resume()
        return true
    }
}

final class FixtureService: NSObject, ExtensionKitService {
    func exchange(_ bytes: Data, files: [FileHandle], reply: @escaping @Sendable (Data) -> Void) {
        let request: ExtensionKitProtocol.Request
        do {
            request = try ExtensionKitProtocol.decodeRequest(bytes)
        } catch {
            reply(Data())
            return
        }

        #if DEBUG
        if case .command(handler: "containment-crash", arguments: let arguments) = request.operation,
            arguments.isEmpty, files.isEmpty
        {
            // Crash only this fixture process, without accepting selected file handles.
            abort()
        }
        #endif

        let result: ExtensionKitProtocol.Result
        switch request.operation {
        case .hello where files.isEmpty:
            result = .hello(
                .init(
                    .init(commands: [
                        .init(
                            id: "transport", title: "Check signed transport", handler: "transport")
                    ])))
        case .command(handler: "transport", arguments: _) where files.count == 1:
            result = inspect(files[0])
        case .command(handler: "transport", arguments: _) where files.isEmpty:
            result = failure("missing_input", "Select the synthetic transport fixture.")
        default:
            result = failure("invalid_request", "The fixture expects exactly one file handle.")
        }
        reply(
            (try? JSONEncoder().encode(
                ExtensionKitProtocol.Reply(
                    requestID: request.id, result: result))) ?? Data())
    }

    private func inspect(_ file: FileHandle) -> ExtensionKitProtocol.Result {
        // Match only the fixed test payload. Never relay arbitrary selected file data.
        let expected = Data("Pathem ExtensionKit transport fixture\n".utf8)
        guard let data = try? file.read(upToCount: expected.count + 1), data == expected else {
            return failure("invalid_fixture", "The selected file is not the transport fixture.")
        }
        guard let home = getpwuid(getuid())?.pointee.pw_dir else {
            return failure("missing_home", "Could not identify the disposable VM user's home.")
        }
        let path = String(cString: home) + "/Library/Mail/PathemExtensionSpike.fixture"
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        let protectedError = descriptor < 0 ? errno : 0
        if descriptor >= 0 { close(descriptor) }
        return .command(
            .object([
                "pid": .number(Double(getpid())),
                "protectedErrno": .number(Double(protectedError)),
                "selectedFixtureMatches": .bool(true),
            ]))
    }

    private func failure(_ code: String, _ message: String) -> ExtensionKitProtocol.Result {
        .failure(.init(code: code, message: message, recoverable: false))
    }
}
