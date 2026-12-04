import Foundation
import Security

/// Verifies the process on the far side of an ExtensionKit connection.
///
/// `NSXPCConnection.setCodeSigningRequirement(_:)` crashes (NULL xpc_connection) on connections
/// ExtensionKit hands back, so the requirement is checked against the peer's SecCode instead.
/// Known limit: `NSXPCConnection` exposes only a pid publicly (the audit token is private), so a
/// pid reuse race between the check and the first reply is theoretically possible. The extension
/// process is launched and owned by LaunchServices for this connection, which keeps it narrow.
public enum PeerCodeSigning {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case invalidRequirement(String)
        case noPeer
        case unreadablePeer(OSStatus)
        case requirementNotMet(pid: Int32, status: OSStatus)

        public var description: String {
            switch self {
            case .invalidRequirement(let text): "Invalid code signing requirement: \(text)"
            case .noPeer: "The extension connection has no peer process to verify"
            case .unreadablePeer(let status):
                "Could not read the extension's code signature (\(status))"
            case .requirementNotMet(let pid, let status):
                "Extension process \(pid) does not satisfy the required signature (\(status))"
            }
        }
    }

    /// Throws unless the process `pid` satisfies `requirement`.
    public static func verify(pid: Int32, requirement: String) throws {
        guard pid > 0 else { throw Failure.noPeer }
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess,
            let parsed
        else { throw Failure.invalidRequirement(requirement) }
        var guest: SecCode?
        let found = SecCodeCopyGuestWithAttributes(
            nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &guest)
        guard found == errSecSuccess, let guest else { throw Failure.unreadablePeer(found) }
        let status = SecCodeCheckValidity(guest, [], parsed)
        guard status == errSecSuccess else {
            throw Failure.requirementNotMet(pid: pid, status: status)
        }
    }

    /// True when the requirement string compiles.
    public static func isValid(requirement: String) -> Bool {
        var parsed: SecRequirement?
        return SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess
    }
}
