import Foundation

/// Free-form tag names (Finder allows any name, not only the seven colors).
public enum TagName {
    /// The trimmed name, or nil when it cannot be a tag: empty, or containing a line break (the
    /// extended attribute stores "Name\nColorIndex", so a newline in a name would corrupt it).
    public static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isNewline) else { return nil }
        return trimmed
    }
}

extension FileTags {
    /// Add a tag, or recolor it when a tag of that name (case-insensitive) is already there.
    public static func apply(_ tag: FileTag, on url: URL) throws {
        var tags = tags(of: url)
        if let index = tags.firstIndex(where: { sameName($0.name, tag.name) }) {
            tags[index] = tag
        } else {
            tags.append(tag)
        }
        try setTags(tags, on: url)
    }

    /// Remove every tag with this name (case-insensitive). Returns whether anything was removed;
    /// a file that does not carry the tag is left untouched.
    @discardableResult
    public static func remove(named name: String, from url: URL) throws -> Bool {
        let before = tags(of: url)
        let after = before.filter { !sameName($0.name, name) }
        guard after.count != before.count else { return false }
        try setTags(after, on: url)
        return true
    }

    /// The distinct tags carried by any of the files, in first-seen order (names compared
    /// case-insensitively; the first spelling and color win). This is what "Remove Tag" offers.
    public static func union(of urls: [URL]) -> [FileTag] {
        var seen = Set<String>()
        var result: [FileTag] = []
        for url in urls {
            for tag in tags(of: url) where seen.insert(tag.name.lowercased()).inserted {
                result.append(tag)
            }
        }
        return result
    }

    static func sameName(_ a: String, _ b: String) -> Bool {
        a.caseInsensitiveCompare(b) == .orderedSame
    }
}

extension LabelSet {
    /// Add the label, or replace the color of the one with the same name (case-insensitive).
    public mutating func upsert(_ label: FileLabel) {
        if let index = labels.firstIndex(where: { FileTags.sameName($0.name, label.name) }) {
            labels[index] = FileLabel(name: labels[index].name, color: label.color)
        } else {
            labels.append(label)
        }
    }

    public mutating func remove(named name: String) {
        labels.removeAll { FileTags.sameName($0.name, name) }
    }

    /// Rename a label. Refused (returns false) when the new name is invalid or already used by
    /// another label, so two entries can never collapse into one tag.
    @discardableResult
    public mutating func rename(_ old: String, to new: String) -> Bool {
        guard let clean = TagName.normalized(new),
            let index = labels.firstIndex(where: { FileTags.sameName($0.name, old) }),
            !labels.enumerated().contains(where: {
                $0.offset != index && FileTags.sameName($0.element.name, clean)
            })
        else { return false }
        labels[index].name = clean
        return true
    }
}

/// What a Spotlight tag lookup produced: the files, or the reason it could not be asked.
public enum TagIndexResult: Sendable, Equatable {
    case files([URL])
    case unavailable(reason: String)
}

/// Finds files carrying a tag. Spotlight is the only way to find them without walking the disk.
public protocol TagIndex: Sendable {
    func urls(taggedWith name: String) -> TagIndexResult
}

public struct SpotlightTagIndex: TagIndex {
    public init() {}

    public static func query(forTag name: String) -> String {
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(
            of: "\"", with: "\\\"")
        return "kMDItemUserTags == \"\(escaped)\""
    }

    /// nil when `mdutil -s` output says the volume is being indexed; otherwise the reason.
    public static func unavailableReason(mdutilOutput: String) -> String? {
        let text = mdutilOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "Spotlight did not answer" }
        if text.lowercased().contains("disabled") { return "Spotlight indexing is off" }
        return nil
    }

    public func urls(taggedWith name: String) -> TagIndexResult {
        guard let status = Self.run("/usr/bin/mdutil", ["-s", "/"]) else {
            return .unavailable(reason: "Spotlight did not answer")
        }
        if let reason = Self.unavailableReason(mdutilOutput: status) {
            return .unavailable(reason: reason)
        }
        guard let out = Self.run("/usr/bin/mdfind", ["-0", Self.query(forTag: name)]) else {
            return .unavailable(reason: "Spotlight search failed")
        }
        let paths = out.split(separator: "\0").map(String.init).filter { !$0.isEmpty }
        return .files(paths.map { URL(fileURLWithPath: $0) })
    }

    private static func run(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Renames, recolors or deletes a tag on the files that already carry it, found through
/// Spotlight. It never claims more than it did: an unavailable index touches nothing, and the
/// report says which part could not be done.
public enum TagRewriter {
    public struct Report: Sendable, Equatable {
        public var updated = 0
        public var failed: [URL] = []
        public var indexUnavailableReason: String?
        /// True only when the index answered and every file it returned was handled.
        public var isComplete: Bool { indexUnavailableReason == nil && failed.isEmpty }
        public var message: String
    }

    public static func rename(_ old: String, to new: String, color: FileTag.Color?, index: TagIndex)
        -> Report
    {
        run(old, index: index, verb: "renamed") { tags in
            var seen = Set<String>()
            var out: [FileTag] = []
            for tag in tags {
                let next =
                    FileTags.sameName(tag.name, old)
                    ? FileTag(name: new, color: color ?? tag.color) : tag
                if seen.insert(next.name.lowercased()).inserted { out.append(next) }
            }
            return out
        }
    }

    public static func recolor(_ name: String, to color: FileTag.Color, index: TagIndex) -> Report {
        run(name, index: index, verb: "recolored") { tags in
            tags.map {
                FileTags.sameName($0.name, name) ? FileTag(name: $0.name, color: color) : $0
            }
        }
    }

    public static func delete(_ name: String, index: TagIndex) -> Report {
        run(name, index: index, verb: "removed") { tags in
            tags.filter { !FileTags.sameName($0.name, name) }
        }
    }

    private static func run(
        _ name: String, index: TagIndex, verb: String, transform: ([FileTag]) -> [FileTag]
    ) -> Report {
        switch index.urls(taggedWith: name) {
        case .unavailable(let reason):
            return Report(
                indexUnavailableReason: reason,
                message:
                    "\(reason), so files that already carry the tag \"\(name)\" were not changed.")
        case .files(let urls):
            var report = Report(message: "")
            for url in urls {
                guard FileManager.default.fileExists(atPath: url.path) else {
                    report.failed.append(url)
                    continue
                }
                let before = FileTags.tags(of: url)
                guard before.contains(where: { FileTags.sameName($0.name, name) }) else { continue }
                do {
                    try FileTags.setTags(transform(before), on: url)
                    report.updated += 1
                } catch {
                    report.failed.append(url)
                }
            }
            var text =
                "Tag \"\(name)\" \(verb) on \(report.updated) file\(report.updated == 1 ? "" : "s") that Spotlight found."
            if !report.failed.isEmpty {
                text += " \(report.failed.count) could not be written."
            }
            text += " Files Spotlight has not indexed are not included."
            report.message = text
            return report
        }
    }
}
