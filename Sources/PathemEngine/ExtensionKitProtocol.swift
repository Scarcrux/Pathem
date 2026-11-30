import Foundation

/// The ExtensionKit wire contract is independent of the legacy executable manifest.
/// The system supplies the extension identity. Replies carry only declarative contributions
/// and data, and never name a binary for the host to launch.
public enum ExtensionKitProtocol {
    public static let pointIdentifier = "com.scarcrux.pathem.extension"
    public static let version = 1
    public static let maximumColumnBatch = 128

    public struct Contributions: Codable, Sendable, Equatable {
        public var commands: [ExtensionManifest.Command]
        public var menuItems: [ExtensionManifest.MenuItem]
        public var keybindings: [ExtensionManifest.Keybinding]
        public var columns: [ExtensionManifest.Column]

        public init(_ source: ExtensionManifest.Contributes = .init()) {
            commands = source.commands
            menuItems = source.menuItems
            keybindings = source.keybindings
            columns = source.columns
        }
    }

    public enum Operation: Codable, Sendable, Equatable {
        case hello
        case command(handler: String, arguments: [String: JSONValue])
        /// Positions refer to the files provided separately by the host, in request order.
        case column(handler: String, fileCount: Int)
    }

    public struct Request: Codable, Sendable, Equatable {
        public let version: Int
        public let id: UUID
        public let operation: Operation

        public init(
            _ operation: Operation, id: UUID = UUID(), version: Int = ExtensionKitProtocol.version
        ) {
            self.operation = operation
            self.id = id
            self.version = version
        }
    }

    public enum Result: Codable, Sendable, Equatable {
        case hello(Contributions)
        case command(JSONValue)
        case column([JSONValue])
        case failure(ExtensionProtocol.Failure)
    }

    public struct Reply: Codable, Sendable, Equatable {
        public let version: Int
        public let requestID: UUID
        public let result: Result

        public init(requestID: UUID, result: Result, version: Int = ExtensionKitProtocol.version) {
            self.requestID = requestID
            self.result = result
            self.version = version
        }
    }

    public enum ContractError: Error, Equatable {
        case versionMismatch
        case invalidColumnBatch
        case mismatchedReply
    }

    public static func decodeRequest(_ bytes: Data) throws -> Request {
        try ExtensionProtocol.checkJSON(bytes)
        let request = try JSONDecoder().decode(Request.self, from: bytes)
        try validate(request)
        return request
    }

    public static func decodeReply(_ bytes: Data, for request: Request) throws -> Reply {
        try validate(request)
        try ExtensionProtocol.checkJSON(bytes)
        let reply = try JSONDecoder().decode(Reply.self, from: bytes)
        guard reply.version == version else { throw ContractError.versionMismatch }
        guard reply.requestID == request.id else { throw ContractError.mismatchedReply }
        switch (request.operation, reply.result) {
        case (.hello, .hello), (.command, .command), (_, .failure):
            break
        case (.column(_, let count), .column(let values)) where count == values.count:
            break
        default:
            throw ContractError.mismatchedReply
        }
        return reply
    }

    private static func validate(_ request: Request) throws {
        guard request.version == version else { throw ContractError.versionMismatch }
        if case .column(_, let count) = request.operation, !(1...maximumColumnBatch).contains(count)
        {
            throw ContractError.invalidColumnBatch
        }
    }
}

/// NSXPC uses Foundation types across the boundary. The data envelopes are decoded
/// and validated against the versioned Swift contract above.
@objc(PathemExtensionKitService)
public protocol ExtensionKitService {
    func exchange(_ request: Data, files: [FileHandle], reply: @escaping @Sendable (Data) -> Void)
}
