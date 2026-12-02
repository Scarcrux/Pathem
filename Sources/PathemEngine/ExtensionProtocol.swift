import Foundation

/// Shared JSON limits and failure model for ExtensionKit messages.
public enum ExtensionProtocol {
    public static let maximumBytes = 1024 * 1024

    static func checkJSON(_ data: Data, limit: Int = maximumBytes) throws {
        guard data.count <= limit, String(data: data, encoding: .utf8) != nil else {
            throw MalformedResponse("Invalid UTF-8 or JSON byte limit exceeded.")
        }
        var depth = 0
        var quoted = false
        var escaped = false
        for byte in data {
            if quoted {
                if escaped {
                    escaped = false
                } else if byte == 92 {
                    escaped = true
                } else if byte == 34 {
                    quoted = false
                }
            } else if byte == 34 {
                quoted = true
            } else if byte == 123 || byte == 91 {
                depth += 1
                guard depth <= 32 else { throw MalformedResponse("JSON nesting limit exceeded.") }
            } else if byte == 125 || byte == 93 {
                depth -= 1
                guard depth >= 0 else { throw MalformedResponse("Invalid JSON structure.") }
            }
        }
    }

    public struct Failure: Codable, Sendable, Equatable {
        public let code: String
        public let message: String
        public let recoverable: Bool

        public init(code: String, message: String, recoverable: Bool) {
            self.code = code
            self.message = message
            self.recoverable = recoverable
        }
    }

    /// Signals a response that couldn't be framed or parsed.
    public struct MalformedResponse: Error, Equatable {
        public let detail: String
        public init(_ detail: String) { self.detail = detail }
    }
}
