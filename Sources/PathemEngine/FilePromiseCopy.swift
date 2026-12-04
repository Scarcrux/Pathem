import Darwin
import Foundation

public enum FilePromiseCopy {
    public static func fulfill(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(
            ".pathem-promise-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else { throw posixError(errno) }
        defer { try? fm.removeItem(at: staging) }
        let payload = staging.appendingPathComponent("payload")
        try fm.copyItem(at: source, to: payload)

        if renamex_np(payload.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == EEXIST else { throw posixError(code) }

        // Some receivers supply an empty regular file. Append through its descriptor
        // without truncating or unlinking it, even if another process writes to it.
        var item = stat()
        guard lstat(payload.path, &item) == 0 else { throw posixError(errno) }
        guard item.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EEXIST) }
        let fd = open(destination.path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_APPEND | O_CLOEXEC)
        guard fd >= 0 else { throw posixError(errno) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw posixError(errno) }
        guard fstat(fd, &item) == 0 else { throw posixError(errno) }
        guard item.st_mode & S_IFMT == S_IFREG, item.st_size == 0, item.st_nlink == 1 else {
            throw POSIXError(.EEXIST)
        }
        let input = try FileHandle(forReadingFrom: payload)
        while let data = try input.read(upToCount: 256 * 1024), !data.isEmpty {
            try output.write(contentsOf: data)
        }
        try output.close()
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
