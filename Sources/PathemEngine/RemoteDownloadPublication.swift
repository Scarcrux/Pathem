import Darwin
import Foundation

/// One download job owns a private, destination-adjacent staging directory. The provider
/// sees only this path. Each retry creates it afresh, and cleanup never touches the final URL.
public struct RemoteDownloadPublication: Sendable {
    private let destination: URL
    private let staging: URL
    public var progressFile: URL { staging.appendingPathComponent("download") }

    public init(destination: URL) {
        let directory = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        self.destination = directory.appendingPathComponent(destination.lastPathComponent)
        staging = directory.appendingPathComponent(
            ".pathem-download-\(UUID().uuidString)", isDirectory: true)
    }

    public func receive(
        isolation: isolated (any Actor)? = #isolation,
        _ download: (URL) async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        guard mkdir(staging.path, 0o700) == 0 else { throw Self.posixError(errno) }
        defer { try? FileManager.default.removeItem(at: staging) }
        try await download(progressFile)
        try Task.checkCancellation()

        var info = stat()
        guard lstat(progressFile.path, &info) == 0 else { throw Self.posixError(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        // An occupied destination (including dangling symlinks) loses no bytes. A successful
        // rename publishes the whole file without copying it across volumes.
        guard renamex_np(progressFile.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw Self.posixError(errno)
        }
    }

    private static func posixError(_ value: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: value) ?? .EIO)
    }
}
