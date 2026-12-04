import Foundation
import Testing

@testable import PathemEngine

@Suite struct FilePromiseCopyTests {
    @Test func preservesOccupiedDestinationsAndFillsEmptyPlaceholders() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let payload = Data("promised bytes".utf8)
        let original = Data("existing bytes".utf8)
        try payload.write(to: source)

        let file = root.appendingPathComponent("occupied")
        try original.write(to: file)
        #expect(throws: POSIXError.self) {
            try FilePromiseCopy.fulfill(from: source, to: file)
        }
        #expect(try Data(contentsOf: file) == original)

        let directory = root.appendingPathComponent("directory")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let child = directory.appendingPathComponent("child")
        try original.write(to: child)
        #expect(throws: POSIXError.self) {
            try FilePromiseCopy.fulfill(from: source, to: directory)
        }
        #expect(try Data(contentsOf: child) == original)

        let link = root.appendingPathComponent("link")
        let empty = root.appendingPathComponent("placeholder")
        try Data().write(to: empty)
        try fm.createSymbolicLink(at: link, withDestinationURL: empty)
        #expect(throws: POSIXError.self) {
            try FilePromiseCopy.fulfill(from: source, to: link)
        }
        #expect(try Data(contentsOf: empty).isEmpty)

        try FilePromiseCopy.fulfill(from: source, to: empty)
        #expect(try Data(contentsOf: empty) == payload)

        let fresh = root.appendingPathComponent("fresh")
        try FilePromiseCopy.fulfill(from: source, to: fresh)
        #expect(try Data(contentsOf: fresh) == payload)
    }
}
