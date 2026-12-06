import ExtensionFoundation
import Foundation

@main
struct ExampleExtension: AppExtension {
    var configuration: Configuration { Configuration() }
}

struct Configuration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        let interface = NSXPCInterface(with: Service.self)
        let classes = NSSet(array: [NSArray.self, FileHandle.self]) as! Set<AnyHashable>
        interface.setClasses(
            classes, for: #selector(Service.exchange(_:files:reply:)),
            argumentIndex: 1, ofReply: false)
        connection.exportedInterface = interface
        connection.exportedObject = CountService()
        connection.resume()
        return true
    }
}

@objc(PathemExtensionKitService)
protocol Service {
    func exchange(_ request: Data, files: [FileHandle], reply: @escaping @Sendable (Data) -> Void)
}

private struct Request: Decodable {
    enum Operation: Decodable {
        case hello
        // The example accepts no arguments. A command that defines arguments should
        // decode exactly the JSON values it documents.
        case command(handler: String, arguments: [String: String])
    }

    let version: Int
    let id: UUID
    let operation: Operation
}

private struct Reply: Encodable {
    struct Command: Encodable {
        let id: String
        let title: String
        let handler: String
    }

    struct Contributions: Encodable {
        let commands: [Command]
        let menuItems: [String] = []
        let keybindings: [String] = []
        let columns: [String] = []
    }

    struct Failure: Encodable {
        let code: String
        let message: String
        let recoverable: Bool
    }

    enum Result: Encodable {
        case hello(Contributions)
        case command(Int)
        case failure(Failure)
    }

    let version = 1
    let requestID: UUID
    let result: Result
}

final class CountService: NSObject, Service {
    static let handler = "count-prefix-bytes"
    static let maximumBytes = 64 * 1024

    func exchange(_ request: Data, files: [FileHandle], reply: @escaping @Sendable (Data) -> Void) {
        guard request.count <= 1 << 20,
            let decoded = try? JSONDecoder().decode(Request.self, from: request),
            decoded.version == 1
        else {
            reply(Data())
            return
        }
        let result: Reply.Result
        switch decoded.operation {
        case .hello where files.isEmpty:
            result = .hello(
                .init(commands: [
                    .init(
                        id: Self.handler, title: "Count bytes (up to 64 KiB)", handler: Self.handler
                    )
                ]))
        case .command(handler: Self.handler, let arguments)
        where arguments.isEmpty && files.count == 1:
            do {
                result = .command(try files[0].read(upToCount: Self.maximumBytes)?.count ?? 0)
            } catch {
                result = .failure(
                    .init(
                        code: "read_failed", message: "Could not read the selected file.",
                        recoverable: true))
            }
        default:
            result = .failure(
                .init(
                    code: "invalid_input", message: "Select one local file.",
                    recoverable: true))
        }
        reply((try? JSONEncoder().encode(Reply(requestID: decoded.id, result: result))) ?? Data())
    }
}
