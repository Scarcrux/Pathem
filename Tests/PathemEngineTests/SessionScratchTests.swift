import Foundation
import Testing

@testable import PathemEngine

struct SessionScratchTests {
    @Test func preparationNeverSweepsAnotherSessionOrAnExistingWorkingCopy() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("scratch-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let first = SessionScratch(base: root)
        let second = SessionScratch(base: root)
        #expect(first.root != second.root)
        try first.prepare()
        let remote = first.remote.appendingPathComponent("editing.txt")
        let archive = first.archives.appendingPathComponent("working.txt")
        try Data("unsaved remote edits".utf8).write(to: remote)
        try Data("unsaved archive edits".utf8).write(to: archive)
        try second.prepare()
        try first.prepare()
        #expect(try Data(contentsOf: remote) == Data("unsaved remote edits".utf8))
        #expect(try Data(contentsOf: archive) == Data("unsaved archive edits".utf8))
        #expect(fm.fileExists(atPath: second.remote.path))
    }

    @Test func sameNamedRemoteOpensHaveSeparateWorkingCopiesBeforeEitherWrites() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: base) }
        let scratch = SessionScratch(base: base)

        async let left = scratch.reserveRemoteOpen(named: "report.txt")
        async let right = scratch.reserveRemoteOpen(named: "report.txt")
        let (first, second) = try await (left, right)

        #expect(first != second)
        #expect(first.lastPathComponent == second.lastPathComponent)
        #expect(!manager.fileExists(atPath: first.path))
        #expect(!manager.fileExists(atPath: second.path))

        let firstDownload = RemoteDownloadPublication(destination: first)
        let secondDownload = RemoteDownloadPublication(destination: second)
        async let firstWrite: Void = firstDownload.receive { try Data([1]).write(to: $0) }
        async let secondWrite: Void = secondDownload.receive { try Data([2]).write(to: $0) }
        _ = try await (firstWrite, secondWrite)

        #expect(try Data(contentsOf: first) == Data([1]))
        #expect(try Data(contentsOf: second) == Data([2]))
    }

}
