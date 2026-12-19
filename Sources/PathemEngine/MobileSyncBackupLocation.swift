import Foundation

/// Moves the folder Finder uses for iPhone backups (`~/Library/Application Support/MobileSync/
/// Backup`, a path Finder always writes to and cannot be told to change) onto another volume by
/// replacing it with a symlink. The data is never at risk: backups are copied to a staging folder
/// on the target, verified (file count, byte size, SHA-256 of each backup's manifest files), only
/// then is the original folder renamed aside, the symlink installed and re-checked, and the
/// original removed last. Any failure or cancellation before that point leaves the originals
/// exactly where they were. `root` is injectable so tests use temp directories.
public struct MobileSyncBackupLocation {
    public enum Failure: Error, Equatable {
        case backupRunning
        case alreadyRelocated(target: URL)
        case notRelocated
        case rootMissing
        case targetUnavailable(URL)
        case targetNotEmpty(URL)
        case targetInsideSource
        case insufficientSpace(needed: Int64, available: Int64)
        case verificationFailed(String)
        case cancelled
        case io(String)
    }

    /// What the settings page shows.
    public enum State: Equatable {
        case defaultLocation(exists: Bool)
        case relocated(target: URL, targetAvailable: Bool)
    }

    /// The points at which a run can be interrupted; the test seam and the cancel check share it.
    public enum Step: String, CaseIterable, Sendable {
        case preflight, copied, verified, promoted, aside, linked
    }

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MobileSync/Backup")
    }

    /// Files whose hashes must match: they describe the whole backup.
    static let manifestFiles = ["Manifest.plist", "Manifest.db", "Info.plist", "Status.plist"]

    public let root: URL
    private let isBackupRunning: () -> Bool
    private let freeSpace: (URL) -> Int64?
    private let checkpoint: (Step) throws -> Void
    private let fm = FileManager.default

    public init(
        root: URL = MobileSyncBackupLocation.defaultRoot,
        isBackupRunning: (() -> Bool)? = nil,
        freeSpace: ((URL) -> Int64?)? = nil,
        checkpoint: @escaping (Step) throws -> Void = { _ in }
    ) {
        self.root = root
        self.isBackupRunning = isBackupRunning ?? { Self.looksActive(root) }
        self.freeSpace = freeSpace ?? Self.volumeFreeSpace
        self.checkpoint = checkpoint
    }

    // MARK: State

    public func state() -> State {
        guard let target = linkTarget() else {
            return .defaultLocation(exists: fm.fileExists(atPath: root.path))
        }
        var isDir: ObjCBool = false
        let available = fm.fileExists(atPath: target.path, isDirectory: &isDir) && isDir.boolValue
        return .relocated(target: target, targetAvailable: available)
    }

    private func linkTarget() -> URL? {
        guard let dest = try? fm.destinationOfSymbolicLink(atPath: root.path) else { return nil }
        return URL(
            fileURLWithPath: dest, relativeTo: root.deletingLastPathComponent()
        ).standardizedFileURL
    }

    // MARK: Move

    /// Move the backups to `target` and leave a symlink at `root`.
    public func move(to target: URL, cancelled: () -> Bool = { false }) throws {
        if isBackupRunning() { throw Failure.backupRunning }
        if let existing = linkTarget() { throw Failure.alreadyRelocated(target: existing) }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            throw Failure.rootMissing
        }
        let target = target.standardizedFileURL
        let realRoot = root.resolvingSymlinksInPath().path
        if target.resolvingSymlinksInPath().path.hasPrefix(realRoot + "/")
            || target.resolvingSymlinksInPath().path == realRoot
        {
            throw Failure.targetInsideSource
        }
        try prepareTarget(target)
        let items = try children(of: root)
        let needed = try items.reduce(Int64(0)) { $0 + (try Self.treeSize($1)) }
        try requireSpace(needed, on: target)
        try step(.preflight, cancelled)

        let staging = target.appendingPathComponent(".pathem-staging-\(UUID().uuidString)")
        let names = items.map(\.lastPathComponent)
        // On any failure the copies on the target are discarded (originals were never touched),
        // so a retry finds an empty target again.
        func discardCopies() {
            try? fm.removeItem(at: staging)
            for name in names { try? fm.removeItem(at: target.appendingPathComponent(name)) }
        }
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            for item in items {
                try copyTree(
                    item, to: staging.appendingPathComponent(item.lastPathComponent), cancelled)
            }
            try step(.copied, cancelled)
            for item in items {
                try verify(item, staging.appendingPathComponent(item.lastPathComponent))
            }
            try step(.verified, cancelled)
            for item in items {  // same volume: an atomic rename into place
                try fm.moveItem(
                    at: staging.appendingPathComponent(item.lastPathComponent),
                    to: target.appendingPathComponent(item.lastPathComponent))
            }
            try? fm.removeItem(at: staging)
            try step(.promoted, cancelled)
        } catch {
            discardCopies()
            throw Self.wrap(error)
        }

        // The point of no easy return: re-check, then swap with the original kept aside.
        let aside = root.deletingLastPathComponent()
            .appendingPathComponent(".Backup.pathem-original-\(UUID().uuidString)")
        do {
            if isBackupRunning() { throw Failure.backupRunning }
            try fm.moveItem(at: root, to: aside)
            do {
                try step(.aside, cancelled)
                try fm.createSymbolicLink(at: root, withDestinationURL: target)
                try verifyLink(expecting: items.map(\.lastPathComponent), at: target)
                try step(.linked, cancelled)
            } catch {
                try? fm.removeItem(at: root)  // a symlink we made, never a directory
                try fm.moveItem(at: aside, to: root)
                throw error
            }
        } catch {
            discardCopies()
            throw Self.wrap(error)
        }
        try? fm.removeItem(at: aside)  // the verified copy is live; a failure here only leaves clutter
    }

    // MARK: Restore

    /// Reverse `move`: copy the backups back into a real folder and drop the symlink.
    /// `removeTargetCopy` deletes only the verified copies, and only after the swap succeeded.
    public func restoreDefault(removeTargetCopy: Bool = true, cancelled: () -> Bool = { false })
        throws
    {
        if isBackupRunning() { throw Failure.backupRunning }
        guard let target = linkTarget() else { throw Failure.notRelocated }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue else {
            throw Failure.targetUnavailable(target)
        }
        let parent = root.deletingLastPathComponent()
        let items = try children(of: target)
        let needed = try items.reduce(Int64(0)) { $0 + (try Self.treeSize($1)) }
        try requireSpace(needed, on: parent)
        try step(.preflight, cancelled)

        let staging = parent.appendingPathComponent(".Backup.pathem-restore-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            for item in items {
                try copyTree(
                    item, to: staging.appendingPathComponent(item.lastPathComponent), cancelled)
            }
            try step(.copied, cancelled)
            for item in items {
                try verify(item, staging.appendingPathComponent(item.lastPathComponent))
            }
            try step(.verified, cancelled)
            try step(.promoted, cancelled)
        } catch {
            try? fm.removeItem(at: staging)
            throw Self.wrap(error)
        }
        do {
            if isBackupRunning() { throw Failure.backupRunning }
            try fm.removeItem(at: root)  // the symlink only; the data lives on in `target`
            do {
                try step(.aside, cancelled)
                try fm.moveItem(at: staging, to: root)
                try step(.linked, cancelled)
            } catch {
                // Put the link back so the backups stay reachable, then discard the staging copy.
                if !fm.fileExists(atPath: root.path) {
                    try? fm.createSymbolicLink(at: root, withDestinationURL: target)
                }
                try? fm.removeItem(at: staging)
                throw error
            }
        } catch {
            try? fm.removeItem(at: staging)
            throw Self.wrap(error)
        }
        if removeTargetCopy {
            for item in items { try? fm.removeItem(at: item) }
        }
    }

    // MARK: Helpers

    private func step(_ step: Step, _ cancelled: () -> Bool) throws {
        if cancelled() { throw Failure.cancelled }
        try checkpoint(step)
    }

    private static func wrap(_ error: Error) -> Error {
        error is Failure ? error : Failure.io(error.localizedDescription)
    }

    private func children(of directory: URL) throws -> [URL] {
        try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { !["." + "DS_Store"].contains($0.lastPathComponent) }
    }

    private func prepareTarget(_ target: URL) throws {
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: target.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw Failure.targetUnavailable(target) }
            let existing = (try? fm.contentsOfDirectory(atPath: target.path)) ?? []
            if existing.contains(where: { $0 != ".DS_Store" && $0 != ".localized" }) {
                throw Failure.targetNotEmpty(target)
            }
        } else {
            // An unmounted volume's folder cannot be created (its parent is missing).
            do { try fm.createDirectory(at: target, withIntermediateDirectories: false) } catch {
                throw Failure.targetUnavailable(target)
            }
        }
        guard fm.isWritableFile(atPath: target.path) else {
            throw Failure.targetUnavailable(target)
        }
    }

    private func requireSpace(_ needed: Int64, on url: URL) throws {
        guard let available = freeSpace(url) else { return }
        // A 1 percent margin plus 64 MB for filesystem overhead.
        if available < needed + needed / 100 + 64 << 20 {
            throw Failure.insufficientSpace(needed: needed, available: available)
        }
    }

    private func copyTree(_ source: URL, to destination: URL, _ cancelled: () -> Bool) throws {
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            try fm.copyItem(at: source, to: destination)
        } else if values.isDirectory == true {
            try fm.createDirectory(at: destination, withIntermediateDirectories: false)
            for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
                try copyTree(
                    child, to: destination.appendingPathComponent(child.lastPathComponent),
                    cancelled)
            }
            if let attrs = try? fm.attributesOfItem(atPath: source.path) {
                try? fm.setAttributes(
                    attrs.filter { $0.key == .modificationDate }, ofItemAtPath: destination.path)
            }
        } else {
            if cancelled() { throw Failure.cancelled }
            try fm.copyItem(at: source, to: destination)
        }
    }

    /// Same file count, same total bytes, and identical hashes for every manifest file.
    private func verify(_ source: URL, _ copy: URL) throws {
        let a = try Self.census(source)
        let b = try Self.census(copy)
        guard a.files == b.files, a.bytes == b.bytes else {
            throw Failure.verificationFailed(
                "\(source.lastPathComponent): \(a.files) files / \(a.bytes) bytes vs \(b.files) / \(b.bytes)"
            )
        }
        for name in Self.manifestFiles {
            let original = source.appendingPathComponent(name)
            guard fm.fileExists(atPath: original.path) else { continue }
            let h1 = try? FileHasher.hash(original)
            let h2 = try? FileHasher.hash(copy.appendingPathComponent(name))
            guard let h1, let h2, h1 == h2 else {
                throw Failure.verificationFailed("\(source.lastPathComponent)/\(name) hash differs")
            }
        }
    }

    private func verifyLink(expecting names: [String], at target: URL) throws {
        guard linkTarget()?.path == target.path,
            let listed = try? fm.contentsOfDirectory(atPath: root.path),
            Set(names).isSubset(of: Set(listed))
        else {
            throw Failure.verificationFailed("the symlink does not resolve to the copied backups")
        }
    }

    static func census(_ url: URL) throws -> (files: Int, bytes: Int64) {
        var files = 0
        var bytes: Int64 = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard
            let walker = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: keys, options: [])
        else { throw Failure.io("cannot read \(url.lastPathComponent)") }
        for case let item as URL in walker {
            let v = try item.resourceValues(forKeys: Set(keys))
            if v.isRegularFile == true {
                files += 1
                bytes += Int64(v.fileSize ?? 0)
            }
        }
        if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return (1, Int64(size))
        }
        return (files, bytes)
    }

    static func treeSize(_ url: URL) throws -> Int64 { try census(url).bytes }

    static func volumeFreeSpace(_ url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Heuristic for "a backup or sync is in progress": a Status.plist whose snapshot is not
    /// finished and was touched in the last ten minutes, or any file written in the last two.
    public static func looksActive(_ root: URL, now: Date = Date()) -> Bool {
        let fm = FileManager.default
        guard let backups = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return false }
        for backup in backups {
            let status = backup.appendingPathComponent("Status.plist")
            if let data = try? Data(contentsOf: status),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [String: Any],
                let state = plist["SnapshotState"] as? String, state != "finished",
                let modified = (try? status.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate, now.timeIntervalSince(modified) < 600
            {
                return true
            }
            guard
                let walker = fm.enumerator(
                    at: backup, includingPropertiesForKeys: [.contentModificationDateKey])
            else { continue }
            var checked = 0
            for case let file as URL in walker {
                checked += 1
                if checked > 2000 { break }
                if let m = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate, now.timeIntervalSince(m) < 120
                {
                    return true
                }
            }
        }
        return false
    }
}

extension MobileSyncBackupLocation: @unchecked Sendable {}
