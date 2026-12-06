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
        case sandboxNotEnabled
        case requirementNotMet(pid: Int32, status: OSStatus)

        public var description: String {
            switch self {
            case .invalidRequirement(let text): "Invalid code signing requirement: \(text)"
            case .noPeer: "The extension connection has no peer process to verify"
            case .unreadablePeer(let status):
                "Could not read the extension's code signature (\(status))"
            case .sandboxNotEnabled: "The extension does not enable App Sandbox"
            case .requirementNotMet(let pid, let status):
                "Extension process \(pid) does not satisfy the required signature (\(status))"
            }
        }
    }

    /// Throws unless the process `pid` satisfies `requirement`.
    public static func verify(
        pid: Int32, requirement: String, requiresSandbox: Bool = false
    ) throws {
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
        if requiresSandbox {
            let info = try signingInformation(guest)
            let entitlements = info[kSecCodeInfoEntitlementsDict] as? NSDictionary
            guard hasEnabledSandbox(entitlements) else { throw Failure.sandboxNotEnabled }
        }
    }

    static func hasEnabledSandbox(_ entitlements: NSDictionary?) -> Bool {
        guard let sandbox = entitlements?["com.apple.security.app-sandbox"] as? NSNumber else {
            return false
        }
        return CFGetTypeID(sandbox) == CFBooleanGetTypeID() && sandbox.boolValue
    }

    /// Reads a candidate team from the live peer and validates that team's full pin.
    static func verifiedThirdPartyTeam(pid: Int32, bundleID: String) throws -> String {
        guard pid > 0 else { throw Failure.noPeer }
        var guest: SecCode?
        let found = SecCodeCopyGuestWithAttributes(
            nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &guest)
        guard found == errSecSuccess, let guest else { throw Failure.unreadablePeer(found) }
        let info = try signingInformation(guest)
        guard let team = info[kSecCodeInfoTeamIdentifier] as? String,
            let pin = thirdPartyRequirement(bundleID: bundleID, teamID: team)
        else { throw Failure.unreadablePeer(errSecCSUnsigned) }
        try verify(pid: pid, requirement: pin, requiresSandbox: true)
        return team
    }

    private static func signingInformation(_ guest: SecCode) throws -> NSDictionary {
        var signedCode: SecStaticCode?
        let resolved = SecCodeCopyStaticCode(guest, [], &signedCode)
        guard resolved == errSecSuccess, let signedCode else {
            throw Failure.unreadablePeer(resolved)
        }
        var info: CFDictionary?
        let status = SecCodeCopySigningInformation(
            signedCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard status == errSecSuccess, let info else { throw Failure.unreadablePeer(status) }
        return info as NSDictionary
    }

    /// Builds a pin for a verified Developer ID team and a sandboxed extension identifier.
    public static func thirdPartyRequirement(bundleID: String, teamID: String) -> String? {
        guard bundleID.wholeMatch(of: /[A-Za-z0-9-]+(?:[.][A-Za-z0-9-]+)+/) != nil,
            teamID.wholeMatch(of: /[A-Z0-9]{10}/) != nil
        else { return nil }

        return "anchor apple generic and identifier \"\(bundleID)\" "
            + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists "
            + "and certificate leaf[subject.OU] = \"\(teamID)\" "
            + "and entitlement[\"com.apple.security.app-sandbox\"] exists"
    }

    /// True when the requirement string compiles.
    public static func isValid(requirement: String) -> Bool {
        var parsed: SecRequirement?
        return SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess
    }
}
