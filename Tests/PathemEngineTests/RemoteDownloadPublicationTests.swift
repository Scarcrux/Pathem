import Foundation
import Testing

@testable import PathemEngine

struct RemoteDownloadPublicationTests {
    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    @Test func cancelledBytesNeverAppearAtTheFinalPathAndCanBeRetried() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("file")
        let job = RemoteDownloadPublication(destination: destination)
        await #expect(throws: CancellationError.self) {
            try await job.receive { stage in
                try Data([1]).write(to: stage)
                #expect(!FileManager.default.fileExists(atPath: destination.path))
                throw CancellationError()
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        try await job.receive { stage in try Data([1, 2]).write(to: stage) }
        #expect(try Data(contentsOf: destination) == Data([1, 2]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["file"])
    }

    @Test func aSymlinkThatAppearsDuringDownloadIsNotFollowedOrReplaced() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("file")
        let target = root.appendingPathComponent("original")
        try Data([42]).write(to: target)
        let job = RemoteDownloadPublication(destination: destination)
        await #expect(throws: POSIXError(.EEXIST)) {
            try await job.receive { stage in
                try Data([0]).write(to: stage)
                try FileManager.default.createSymbolicLink(
                    at: destination, withDestinationURL: target)
            }
        }
        #expect(try Data(contentsOf: target) == Data([42]))
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: destination.path)
                == target.path)
        #expect(!FileManager.default.fileExists(atPath: job.progressFile.path))
    }
}
