import Foundation

/// How the engine moves an item to the Trash. Production uses the system Trash
/// (`FileManager.trashItem`); tests install a private folder so nothing ever
/// reaches the real `~/.Trash`.
///
/// The override is a `@TaskLocal`, so it is isolated per test even when tests
/// run in parallel. It follows structured concurrency but not a hop onto a
/// `DispatchQueue`; every engine trash call runs synchronously on the caller.
public struct TrashProvider: Sendable {
    /// Moves `url` to the Trash and returns where it landed (nil when unknown).
    public let trashItem: @Sendable (URL) throws -> URL?
    /// The folder searched by name when `trashItem` reports no landing URL.
    public let fallbackFolder: URL

    public init(fallbackFolder: URL, trashItem: @escaping @Sendable (URL) throws -> URL?) {
        self.fallbackFolder = fallbackFolder
        self.trashItem = trashItem
    }

    /// The real Trash through `FileManager.trashItem`.
    public static let system = TrashProvider(
        fallbackFolder: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash")
    ) { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    /// A stand-in Trash at `folder` (created on demand). Items are moved in, and
    /// a name collision gets a numeric suffix, like the real Trash.
    public static func directory(_ folder: URL) -> TrashProvider {
        TrashProvider(fallbackFolder: folder) { url in
            let fm = FileManager.default
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var landing = folder.appendingPathComponent(url.lastPathComponent)
            var n = 2
            let ext = url.pathExtension
            let stem = url.deletingPathExtension().lastPathComponent
            while fm.fileExists(atPath: landing.path)
                || (try? landing.checkResourceIsReachable()) == true
            {
                let name = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
                landing = folder.appendingPathComponent(name)
                n += 1
            }
            try fm.moveItem(at: url, to: landing)
            return landing
        }
    }

    @TaskLocal public static var current: TrashProvider = .system
}
