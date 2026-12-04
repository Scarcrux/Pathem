import Foundation
import Testing

@testable import PathemEngine

@Suite struct ArchiverTests {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "pathem-arc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func canExtractRecognizesExtensions() {
        #expect(Archiver.canExtract(URL(fileURLWithPath: "/a/x.zip")))
        #expect(Archiver.canExtract(URL(fileURLWithPath: "/a/x.tar.gz")))
        #expect(Archiver.canExtract(URL(fileURLWithPath: "/a/x.tgz")))
        #expect(Archiver.canExtract(URL(fileURLWithPath: "/a/x.txt")) == false)
    }

    @Test func zipRoundTripPreservesContent() async throws {
        let work = try tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        // Source items in one folder.
        let src = work.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(
            at: src.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: src.appendingPathComponent("a.txt"))
        try Data("world".utf8).write(to: src.appendingPathComponent("nested/b.txt"))

        let zip = work.appendingPathComponent("out.zip")
        try await Archiver.compress([src], to: zip)
        #expect(FileManager.default.fileExists(atPath: zip.path))

        let out = work.appendingPathComponent("out", isDirectory: true)
        try await Archiver.extract(zip, to: out)
        #expect(
            try String(contentsOf: out.appendingPathComponent("src/a.txt"), encoding: .utf8)
                == "hello")
        #expect(
            try String(contentsOf: out.appendingPathComponent("src/nested/b.txt"), encoding: .utf8)
                == "world")
    }

    @Test func simultaneousCompressionPreservesTheExistingArchive() async throws {
        let work = try tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        let source = work.appendingPathComponent("source.txt")
        let preferred = work.appendingPathComponent("output.zip")
        let existing = Data("keep these bytes".utf8)
        try Data("payload".utf8).write(to: source)
        try existing.write(to: preferred)

        async let first = Archiver.compressKeepingBoth([source], to: preferred)
        async let second = Archiver.compressKeepingBoth([source], to: preferred)
        let outputs = try await [first, second]
        #expect(Set(outputs.map(\.lastPathComponent)) == ["output 2.zip", "output 3.zip"])
        #expect(try Data(contentsOf: preferred) == existing)
        for output in outputs {
            #expect(try await Archiver.list(output) == ["source.txt"])
        }
    }

    @Test func extractHerePreservesAnExistingEntry() async throws {
        let work = try tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        let source = work.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let payload = source.appendingPathComponent("item.txt")
        let existing = work.appendingPathComponent("item.txt")
        let archive = work.appendingPathComponent("source.zip")
        try Data("extracted".utf8).write(to: payload)
        try Data("original".utf8).write(to: existing)
        try await Archiver.compress([payload], to: archive)

        try await Archiver.extractHere(archive, in: work)

        #expect(try String(contentsOf: existing, encoding: .utf8) == "original")
        let renamed = work.appendingPathComponent("item 2.txt")
        #expect(try String(contentsOf: renamed, encoding: .utf8) == "extracted")
    }

    @Test func extractHereRejectsTarParentTraversalBeforePublishing() async throws {
        let work = try tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        let payload = work.appendingPathComponent("payload")
        let archive = work.appendingPathComponent("fixture.tar")
        let destination = work.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: destination.appendingPathComponent("marker"))
        try Data("archive data".utf8).write(to: payload)
        let (_, status, _) = try await RemoteRunner.run(
            "/usr/bin/tar", ["-cf", archive.path, "-s", "|^payload$|../marker|", "payload"],
            cwd: work)
        try #require(status == 0)
        try #require(try await Archiver.list(archive) == ["../marker"])

        await #expect(throws: Archiver.ArchiveError.self) {
            try await Archiver.extractHere(archive, in: destination)
        }

        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["marker"])
        #expect(
            try String(contentsOf: destination.appendingPathComponent("marker"), encoding: .utf8)
                == "original")
    }

    @Test func compressItemsGathersFilesFromDifferentFolders() async throws {
        let work = try tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        // Two files in two SEPARATE folders (the cross-pane drag case) -- plain compress would only
        // catch the first item's folder; compressItems must stage both.
        let f1 = work.appendingPathComponent("one", isDirectory: true)
        let f2 = work.appendingPathComponent("two", isDirectory: true)
        try FileManager.default.createDirectory(at: f1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: f2, withIntermediateDirectories: true)
        let a = f1.appendingPathComponent("a.txt")
        let b = f2.appendingPathComponent("b.txt")
        try Data("aaa".utf8).write(to: a)
        try Data("bbb".utf8).write(to: b)

        let zip = work.appendingPathComponent("both.zip")
        try await Archiver.compressItems([a, b], to: zip)

        let out = work.appendingPathComponent("out", isDirectory: true)
        try await Archiver.extract(zip, to: out)
        #expect(
            try String(contentsOf: out.appendingPathComponent("a.txt"), encoding: .utf8) == "aaa")
        #expect(
            try String(contentsOf: out.appendingPathComponent("b.txt"), encoding: .utf8) == "bbb")
    }
}
