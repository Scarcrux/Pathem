import Foundation

/// An owned namespace, not a license to sweep shared or previous sessions. Opened remote
/// files can still be edited in another application after a Pathem window closes.
public struct SessionScratch: Sendable {
    public let root: URL
    public var remote: URL { root.appendingPathComponent("Remote", isDirectory: true) }
    public var archives: URL { root.appendingPathComponent("Archives", isDirectory: true) }

    public init(base: URL, session: UUID = UUID()) {
        root = base.appendingPathComponent("Pathem-Sessions", isDirectory: true)
            .appendingPathComponent(session.uuidString, isDirectory: true)
    }

    /// Reserve an owned directory before a window dispatches the download. Keep
    /// the original display name and retain completed working copies for editors.
    public func reserveRemoteOpen(named name: String) throws -> URL {
        guard let leaf = RemoteDownloadDestination.safeLocalName(name) else {
            throw RemoteError.unsupported("The remote file has no usable local name.")
        }
        let manager = FileManager.default
        try manager.createDirectory(at: remote, withIntermediateDirectories: true)
        let reservation = remote.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(
            at: reservation, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        return reservation.appendingPathComponent(leaf)
    }

    public func prepare() throws {
        for directory in [remote, archives] {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
        }
    }
}
