import Foundation
import Testing

@testable import PathemEngine

@Suite struct CloudFolderCombineTests {
    private let fm = FileManager.default

    @Test(arguments: ["Desktop", "Documents"])
    func matchesAnExistingCanonicalSibling(_ name: String) throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let source = try makeDirectory("\(name) - Old Mac", in: root)
        let destination = try makeDirectory(name, in: root)
        #expect(CloudFolderCombine.destination(for: source, in: root) == destination)
    }

    @Test func refusesOutsideNestedIncompleteAndMissingFolders() throws {
        let fixture = try makeRoot()
        defer { try? fm.removeItem(at: fixture) }
        let root = try makeDirectory("Cloud", in: fixture)
        let other = try makeDirectory("Other", in: fixture)
        _ = try makeDirectory("Desktop", in: root)
        let outside = try makeDirectory("Desktop - Mac", in: other)
        let nested = try makeDirectory("Desktop - Mac", in: makeDirectory("Subfolder", in: root))
        let incomplete = try makeDirectory("Desktop -   ", in: root)
        let noDestination = try makeDirectory("Documents - Mac", in: root)
        let wrongName = try makeDirectory("Downloads - Mac", in: root)
        let missing = root.appendingPathComponent("Desktop - Missing", isDirectory: true)
        for source in [outside, nested, incomplete, noDestination, wrongName, missing] {
            #expect(CloudFolderCombine.destination(for: source, in: root) == nil)
        }
    }

    @Test func refusesSymlinksOnEitherSide() throws {
        let root = try makeRoot()
        defer { try? fm.removeItem(at: root) }
        let actual = try makeDirectory("Actual", in: root)
        let desktop = try makeDirectory("Desktop", in: root)
        let linkedSource = root.appendingPathComponent("Desktop - Mac", isDirectory: true)
        try fm.createSymbolicLink(at: linkedSource, withDestinationURL: actual)
        #expect(CloudFolderCombine.destination(for: linkedSource, in: root) == nil)

        let source = try makeDirectory("Documents - Mac", in: root)
        let linkedDestination = root.appendingPathComponent("Documents", isDirectory: true)
        try fm.createSymbolicLink(at: linkedDestination, withDestinationURL: desktop)
        #expect(CloudFolderCombine.destination(for: source, in: root) == nil)
    }

    @Test(arguments: ["Desktop", "Documents"])
    func combineMoveThroughHomeLinkKeepsConflictsAndOriginalFolder(_ name: String) throws {
        let fixture = try makeRoot()
        defer { try? fm.removeItem(at: fixture) }
        let home = try makeDirectory("Home", in: fixture)
        let root = try makeDirectory("Cloud", in: home)
        let source = try makeDirectory("\(name) - Old Mac", in: root)
        let destination = try makeDirectory(name, in: home)
        let link = root.appendingPathComponent(name, isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: destination)
        let sourceConflict = source.appendingPathComponent("same.txt")
        let destinationConflict = destination.appendingPathComponent("same.txt")
        let other = source.appendingPathComponent(".notes")
        let original = Data("original".utf8)
        let existing = Data("existing".utf8)
        try original.write(to: sourceConflict)
        try existing.write(to: destinationConflict)
        try original.write(to: other)

        let target = try #require(CloudFolderCombine.destination(for: source, in: root, home: home))
        #expect(target.path == destination.resolvingSymlinksInPath().path)
        let children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        let result = FileOperations.move(urls: children, into: target, onConflict: .skip)
        #expect(result.performed.count == 1)
        #expect(result.skipped.count == 1)
        #expect(result.failures.isEmpty)
        #expect(try Data(contentsOf: sourceConflict) == original)
        #expect(try Data(contentsOf: destinationConflict) == existing)
        #expect(try Data(contentsOf: destination.appendingPathComponent(".notes")) == original)
        #expect(!fm.fileExists(atPath: other.path))
    }

    private func makeRoot() throws -> URL {
        try makeDirectory("pathem-cloud-combine-\(UUID())", in: fm.temporaryDirectory)
    }

    @discardableResult
    private func makeDirectory(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}
