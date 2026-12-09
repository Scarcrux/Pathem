import Foundation

/// Recognizes possible migration folders directly under iCloud Drive.
public enum CloudFolderCombine {
    public static var cloudDriveRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    public static func destination(for source: URL, in root: URL) -> URL? {
        guard source.isFileURL, root.isFileURL else { return nil }
        let source = source.standardizedFileURL
        let root = root.standardizedFileURL
        guard source.deletingLastPathComponent().path == root.path,
            isDirectory(source)
        else { return nil }
        for name in ["Desktop", "Documents"] {
            let prefix = name + " - "
            guard source.lastPathComponent.hasPrefix(prefix),
                !source.lastPathComponent.dropFirst(prefix.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            let destination = root.appendingPathComponent(name, isDirectory: true)
            guard isDirectory(destination),
                source.resolvingSymlinksInPath().path != destination.resolvingSymlinksInPath().path
            else { return nil }
            return destination
        }
        return nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        let fresh = URL(fileURLWithPath: url.path)
        let facts = try? fresh.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return facts?.isDirectory == true && facts?.isSymbolicLink == false
    }
}
