import Foundation

/// Recognizes possible migration folders directly under iCloud Drive.
public enum CloudFolderCombine {
    #if DEBUG
    @TaskLocal public static var fixtureHome: URL?
    #endif

    private static var homeDirectory: URL {
        #if DEBUG
        if let fixtureHome { return fixtureHome }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public static var cloudDriveRoot: URL {
        homeDirectory
            .appendingPathComponent(
                "Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }

    public static func destination(for source: URL, in root: URL) -> URL? {
        destination(for: source, in: root, home: homeDirectory)
    }

    static func destination(for source: URL, in root: URL, home: URL) -> URL? {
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
            let sibling = root.appendingPathComponent(name, isDirectory: true)
            let resolved = sibling.resolvingSymlinksInPath()
            guard source.resolvingSymlinksInPath().path != resolved.path else { return nil }
            if isDirectory(sibling) { return sibling }

            // Desktop & Documents sync can link the canonical iCloud entry to the
            // matching home directory. Return the resolved path for the coordinated move.
            let homeFolder = home.resolvingSymlinksInPath()
                .appendingPathComponent(name, isDirectory: true)
            guard
                (try? sibling.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true,
                resolved.path == homeFolder.path, isDirectory(homeFolder)
            else { return nil }
            return resolved
        }
        return nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        let fresh = URL(fileURLWithPath: url.path)
        let facts = try? fresh.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return facts?.isDirectory == true && facts?.isSymbolicLink == false
    }
}
