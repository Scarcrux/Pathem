import Foundation
import Testing

@testable import PathemEngine

/// F4 (Mission 53.10): free-form named tags, removal of any tag, an editable tag list, and
/// rename / recolor / delete that reach already-tagged files through Spotlight. Real xattrs on
/// real temp files; the Spotlight side is injected so an unavailable index can be exercised.
@Suite struct TagEditingTests {
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pathem-tagedit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func file(_ dir: URL, _ name: String, tags: [FileTag] = []) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        if !tags.isEmpty { try FileTags.setTags(tags, on: url) }
        return url
    }

    /// An index that answers from a fixed list, or reports it is off.
    private struct FakeIndex: TagIndex {
        var answer: TagIndexResult
        func urls(taggedWith name: String) -> TagIndexResult { answer }
    }

    // MARK: Names

    @Test func freeFormNamesAreTrimmedAndValidated() {
        #expect(TagName.normalized("  Quarterly report ") == "Quarterly report")
        #expect(TagName.normalized("") == nil)
        #expect(TagName.normalized("   ") == nil)
        // A newline would corrupt the "Name\nColor" encoding the xattr uses.
        #expect(TagName.normalized("a\nb") == nil)
        #expect(TagName.normalized("Résumé 2026") == "Résumé 2026")
    }

    // MARK: Apply, remove, union

    @Test func applyingAFreeFormTagWritesNameAndColor() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(dir, "a.txt")
        try FileTags.apply(FileTag(name: "Quarterly", color: .purple), on: url)
        #expect(FileTags.tags(of: url) == [FileTag(name: "Quarterly", color: .purple)])
    }

    @Test func applyingAgainRecolorsInsteadOfDuplicating() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(dir, "a.txt", tags: [FileTag(name: "Quarterly", color: .purple)])
        try FileTags.apply(FileTag(name: "quarterly", color: .red), on: url)
        #expect(FileTags.tags(of: url) == [FileTag(name: "quarterly", color: .red)])
    }

    @Test func removingAnyTagByNameKeepsTheOthers() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(
            dir, "a.txt",
            tags: [
                FileTag(name: "Quarterly", color: .purple), FileTag(name: "Home"),
                FileTag(color: .red),
            ])
        #expect(try FileTags.remove(named: "QUARTERLY", from: url))
        #expect(FileTags.tags(of: url).map(\.name) == ["Home", "Red"])
        // Removing a tag that is not there reports false and changes nothing.
        #expect(try !FileTags.remove(named: "Nope", from: url))
        #expect(FileTags.tags(of: url).count == 2)
    }

    @Test func removingTheLastTagClearsTheAttribute() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(dir, "a.txt", tags: [FileTag(name: "Only")])
        _ = try FileTags.remove(named: "Only", from: url)
        #expect(FileTags.tags(of: url).isEmpty)
    }

    @Test func theRemovableTagsAreTheUnionAcrossTheSelection() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try file(
            dir, "a.txt", tags: [FileTag(name: "Quarterly", color: .purple), FileTag(name: "Home")])
        let b = try file(
            dir, "b.txt",
            tags: [FileTag(name: "quarterly", color: .purple), FileTag(name: "Work", color: .blue)])
        let c = try file(dir, "c.txt")
        let union = FileTags.union(of: [a, b, c])
        #expect(union.map(\.name) == ["Quarterly", "Home", "Work"])
    }

    // MARK: The editable tag list

    @Test func theTagListEditsAreExactAndCaseInsensitive() {
        var list = LabelSet(labels: [FileLabel(name: "Work", color: .blue)])
        list.upsert(FileLabel(name: "Taxes", color: .green))
        list.upsert(FileLabel(name: "work", color: .red))  // same tag, recolored
        #expect(
            list.labels == [
                FileLabel(name: "Work", color: .red), FileLabel(name: "Taxes", color: .green),
            ])
        list.rename("TAXES", to: "Tax 2026")
        #expect(list.labels.map(\.name) == ["Work", "Tax 2026"])
        list.remove(named: "work")
        #expect(list.labels == [FileLabel(name: "Tax 2026", color: .green)])
    }

    @Test func renamingOntoAnExistingTagIsRefused() {
        var list = LabelSet(labels: [
            FileLabel(name: "A", color: .red), FileLabel(name: "B", color: .blue),
        ])
        let accepted = list.rename("A", to: "b")
        #expect(!accepted)
        #expect(list.labels.map(\.name) == ["A", "B"])
    }

    @Test func theTagListIsPartOfPreferencesAndOldFilesGetTheStarterSet() throws {
        var prefs = Preferences()
        prefs.tagList.upsert(FileLabel(name: "Taxes", color: .green))
        let data = try JSONEncoder().encode(prefs)
        #expect(try JSONDecoder().decode(Preferences.self, from: data).tagList == prefs.tagList)
        let legacy = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        #expect(legacy.tagList == LabelSet.default)
    }

    // MARK: Rename / recolor / delete through Spotlight

    @Test func renameRewritesEveryFileTheIndexFinds() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try file(
            dir, "a.txt", tags: [FileTag(name: "Old", color: .red), FileTag(name: "Keep")])
        let b = try file(dir, "b.txt", tags: [FileTag(name: "Old", color: .red)])
        let report = TagRewriter.rename(
            "Old", to: "New", color: .green, index: FakeIndex(answer: .files([a, b])))
        #expect(report.updated == 2)
        #expect(report.failed.isEmpty)
        #expect(report.indexUnavailableReason == nil)
        #expect(
            FileTags.tags(of: a) == [FileTag(name: "New", color: .green), FileTag(name: "Keep")])
        #expect(FileTags.tags(of: b) == [FileTag(name: "New", color: .green)])
    }

    @Test func recolorKeepsTheNameAndOrder() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try file(
            dir, "a.txt", tags: [FileTag(name: "First"), FileTag(name: "Old", color: .red)])
        let report = TagRewriter.recolor("Old", to: .blue, index: FakeIndex(answer: .files([a])))
        #expect(report.updated == 1)
        #expect(
            FileTags.tags(of: a) == [FileTag(name: "First"), FileTag(name: "Old", color: .blue)])
    }

    @Test func deleteRemovesTheTagFromEveryFoundFile() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try file(
            dir, "a.txt", tags: [FileTag(name: "Gone", color: .red), FileTag(name: "Stay")])
        let report = TagRewriter.delete("Gone", index: FakeIndex(answer: .files([a])))
        #expect(report.updated == 1)
        #expect(FileTags.tags(of: a) == [FileTag(name: "Stay")])
    }

    @Test func aFileTheIndexReturnsWithoutTheTagIsNotCountedAsUpdated() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stale = try file(dir, "stale.txt", tags: [FileTag(name: "Other")])
        let report = TagRewriter.delete("Gone", index: FakeIndex(answer: .files([stale])))
        #expect(report.updated == 0)
        #expect(FileTags.tags(of: stale) == [FileTag(name: "Other")])
    }

    @Test func aMissingFileIsReportedAsFailedNotUpdated() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ghost = dir.appendingPathComponent("ghost.txt")  // never created
        let report = TagRewriter.delete("Gone", index: FakeIndex(answer: .files([ghost])))
        #expect(report.updated == 0)
        #expect(report.failed == [ghost])
    }

    @Test func anUnavailableIndexTouchesNothingAndSaysSo() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try file(dir, "a.txt", tags: [FileTag(name: "Old", color: .red)])
        let report = TagRewriter.rename(
            "Old", to: "New", color: .red,
            index: FakeIndex(
                answer: .unavailable(reason: "Spotlight indexing is off for this volume")))
        #expect(report.updated == 0)
        #expect(report.indexUnavailableReason == "Spotlight indexing is off for this volume")
        #expect(FileTags.tags(of: a) == [FileTag(name: "Old", color: .red)])
        // The message must say what was not done, and must not read as complete.
        #expect(report.message.contains("not changed"))
        #expect(!report.message.lowercased().contains("renamed everywhere"))
        #expect(!report.isComplete)
    }

    @Test func aFullyAppliedRunIsCompleteAndSaysHowManyFiles() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try file(dir, "a.txt", tags: [FileTag(name: "Old")])
        let report = TagRewriter.delete("Old", index: FakeIndex(answer: .files([a])))
        #expect(report.isComplete)
        #expect(report.message.contains("1"))
    }

    // MARK: The Spotlight query itself

    @Test func theMdfindQueryEscapesQuotesAndBackslashes() {
        #expect(SpotlightTagIndex.query(forTag: "Plain") == "kMDItemUserTags == \"Plain\"")
        #expect(SpotlightTagIndex.query(forTag: "a\"b\\c") == "kMDItemUserTags == \"a\\\"b\\\\c\"")
    }

    @Test func indexOffOutputIsRecognized() {
        #expect(
            SpotlightTagIndex.unavailableReason(mdutilOutput: "/:\n\tIndexing disabled.") != nil)
        #expect(
            SpotlightTagIndex.unavailableReason(mdutilOutput: "/:\n\tIndexing enabled. ") == nil)
        #expect(SpotlightTagIndex.unavailableReason(mdutilOutput: "") != nil)
    }
}
