import Foundation
import Testing

@testable import PathemEngine

@Suite struct TransferReservationsTests {
    @Test func disjointTransfersAndIndependentCompletion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source")
        let target = root.appendingPathComponent("out")
        let sibling = root.appendingPathComponent("out2")
        var locks = TransferReservations()
        let firstReservation = locks.reserve([source, target])
        let first = try #require(firstReservation)
        let conflict = locks.reserve([source, sibling])
        #expect(conflict == nil)
        #expect(locks.conflicts(with: [root]))
        #expect(locks.conflicts(with: [target.appendingPathComponent("child")]))
        #expect(locks.conflicts(with: [root.appendingPathComponent("OUT")]))
        let secondReservation = locks.reserve([sibling])
        let second = try #require(secondReservation)
        locks.release(first)
        locks.release(first)
        #expect(!locks.conflicts(with: [source, target]))
        #expect(locks.conflicts(with: [sibling]))
        locks.release(second)
        #expect(locks.isEmpty)
    }

    @Test func symlinkCannotBypassReservation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let actual = root.appendingPathComponent("folder")
        let link = root.appendingPathComponent("link")
        try fm.createDirectory(at: actual, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createSymbolicLink(at: link, withDestinationURL: actual)
        var locks = TransferReservations()
        let tokenReservation = locks.reserve([link])
        let token = try #require(tokenReservation)
        #expect(locks.conflicts(with: [actual]))
        try fm.removeItem(at: link)
        #expect(locks.conflicts(with: [link]))
        locks.release(token)
        #expect(!locks.conflicts(with: [actual]))
    }
}
