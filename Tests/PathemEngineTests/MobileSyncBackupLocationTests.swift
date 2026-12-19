import Foundation
import Testing

@testable import PathemEngine

@Suite struct MobileSyncBackupLocationTests {
    /// A temp "Library/.../MobileSync" with a Backup folder holding two fake backups.
    struct Fixture {
        let base: URL
        let root: URL
        let target: URL
        init() throws {
            base = FileManager.default.temporaryDirectory
                .appendingPathComponent("pathem-backup-loc-\(UUID().uuidString)")
            root = base.appendingPathComponent("MobileSync/Backup")
            target = base.appendingPathComponent("External/PhoneBackups")
            try FileManager.default.createDirectory(
                at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            for udid in ["AAAA-1111", "BBBB-2222"] {
                let dir = root.appendingPathComponent(udid)
                try FileManager.default.createDirectory(
                    at: dir.appendingPathComponent("ab"), withIntermediateDirectories: true)
                for name in ["Manifest.plist", "Manifest.db", "Info.plist", "Status.plist"] {
                    try Data("\(udid)-\(name)".utf8).write(to: dir.appendingPathComponent(name))
                }
                try Data(repeating: 7, count: 5000).write(
                    to: dir.appendingPathComponent("ab/abcdef"))
            }
        }
        func manager(
            running: Bool = false, free: Int64? = nil,
            checkpoint: @escaping (MobileSyncBackupLocation.Step) throws -> Void = { _ in }
        ) -> MobileSyncBackupLocation {
            MobileSyncBackupLocation(
                root: root, isBackupRunning: { running }, freeSpace: { _ in free ?? 1 << 40 },
                checkpoint: checkpoint)
        }
        func isIntact(at url: URL) -> Bool {
            let fm = FileManager.default
            return ["AAAA-1111", "BBBB-2222"].allSatisfy {
                fm.contents(atPath: url.appendingPathComponent("\($0)/Manifest.db").path)
                    == Data("\($0)-Manifest.db".utf8)
                    && fm.contents(atPath: url.appendingPathComponent("\($0)/ab/abcdef").path)?
                        .count
                        == 5000
            }
        }
        func isSymlink(_ url: URL) -> Bool {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
        }
        func cleanup() { try? FileManager.default.removeItem(at: base) }
    }

    @Test func moveThenRestoreRoundTrips() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let m = f.manager()
        try m.move(to: f.target)
        #expect(f.isSymlink(f.root))
        #expect(f.isIntact(at: f.root))  // reachable through the link
        #expect(f.isIntact(at: f.target))
        #expect(
            m.state() == .relocated(target: f.target.standardizedFileURL, targetAvailable: true))
        // No originals or staging folders linger beside the link.
        let siblings = try FileManager.default.contentsOfDirectory(
            atPath: f.root.deletingLastPathComponent().path)
        #expect(siblings == ["Backup"])

        try m.restoreDefault()
        #expect(!f.isSymlink(f.root))
        #expect(f.isIntact(at: f.root))
        #expect(m.state() == .defaultLocation(exists: true))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.target.path).isEmpty)
    }

    @Test func aRunningBackupBlocksMoveAndRestore() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        #expect(throws: MobileSyncBackupLocation.Failure.backupRunning) {
            try f.manager(running: true).move(to: f.target)
        }
        #expect(!f.isSymlink(f.root) && f.isIntact(at: f.root))
        try f.manager().move(to: f.target)
        #expect(throws: MobileSyncBackupLocation.Failure.backupRunning) {
            try f.manager(running: true).restoreDefault()
        }
        #expect(f.isSymlink(f.root) && f.isIntact(at: f.target))
    }

    @Test func interruptionAtEveryMoveStepLeavesTheOriginalsIntact() throws {
        for failing in MobileSyncBackupLocation.Step.allCases {
            let f = try Fixture()
            defer { f.cleanup() }
            struct Boom: Error {}
            let m = f.manager { step in if step == failing { throw Boom() } }
            #expect(throws: (any Error).self, "step \(failing)") { try m.move(to: f.target) }
            #expect(!f.isSymlink(f.root), "step \(failing)")
            #expect(f.isIntact(at: f.root), "step \(failing)")
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: f.target.path).isEmpty,
                "target cleaned after \(failing)")
            #expect(
                try FileManager.default.contentsOfDirectory(
                    atPath: f.root.deletingLastPathComponent().path) == ["Backup"],
                "no aside folder after \(failing)")
        }
    }

    @Test func cancellationMidCopyLeavesTheOriginalsIntact() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        var calls = 0
        #expect(throws: MobileSyncBackupLocation.Failure.cancelled) {
            try f.manager().move(
                to: f.target,
                cancelled: {
                    calls += 1
                    return calls > 3
                })
        }
        #expect(f.isIntact(at: f.root) && !f.isSymlink(f.root))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.target.path).isEmpty)
    }

    @Test func interruptionAtEveryRestoreStepKeepsTheBackupsReachable() throws {
        for failing in MobileSyncBackupLocation.Step.allCases {
            let f = try Fixture()
            defer { f.cleanup() }
            try f.manager().move(to: f.target)
            struct Boom: Error {}
            let m = f.manager { step in if step == failing { throw Boom() } }
            #expect(throws: (any Error).self, "step \(failing)") { try m.restoreDefault() }
            #expect(f.isIntact(at: f.root), "reachable at root after \(failing)")
            #expect(f.isIntact(at: f.target) || !f.isSymlink(f.root), "step \(failing)")
        }
    }

    @Test func aMissingOrUnmountedTargetIsRefused() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let gone = f.base.appendingPathComponent("Volumes/Unplugged/Backups")  // parent absent
        #expect(
            throws: MobileSyncBackupLocation.Failure.targetUnavailable(gone.standardizedFileURL)
        ) {
            try f.manager().move(to: gone)
        }
        #expect(f.isIntact(at: f.root) && !f.isSymlink(f.root))
    }

    @Test func restoreRefusesWhenTheTargetVolumeIsGoneAndKeepsTheLink() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let m = f.manager()
        try m.move(to: f.target)
        let hidden = f.base.appendingPathComponent("External-away")
        try FileManager.default.moveItem(at: f.base.appendingPathComponent("External"), to: hidden)
        #expect(
            m.state() == .relocated(target: f.target.standardizedFileURL, targetAvailable: false))
        #expect(
            throws: MobileSyncBackupLocation.Failure.targetUnavailable(f.target.standardizedFileURL)
        ) {
            try m.restoreDefault()
        }
        #expect(f.isSymlink(f.root))
        try FileManager.default.moveItem(at: hidden, to: f.base.appendingPathComponent("External"))
        #expect(f.isIntact(at: f.target))
    }

    @Test func aTooSmallTargetIsRefusedBeforeAnythingIsCopied() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        #expect(throws: (any Error).self) { try f.manager(free: 1000).move(to: f.target) }
        do { try f.manager(free: 1000).move(to: f.target) } catch let error
            as MobileSyncBackupLocation.Failure
        {
            guard case .insufficientSpace(let needed, let available) = error else {
                Issue.record("wrong failure \(error)")
                return
            }
            #expect(available == 1000 && needed > 10_000)
        }
        #expect(f.isIntact(at: f.root) && !f.isSymlink(f.root))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.target.path).isEmpty)
    }

    @Test func aNonEmptyTargetIsRefusedAndNeverTouched() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.target, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: f.target.appendingPathComponent("other.txt"))
        #expect(
            throws: MobileSyncBackupLocation.Failure.targetNotEmpty(f.target.standardizedFileURL)
        ) {
            try f.manager().move(to: f.target)
        }
        #expect(
            FileManager.default.contents(atPath: f.target.appendingPathComponent("other.txt").path)
                == Data("keep".utf8))
    }

    @Test func aPreExistingSymlinkIsReportedAndNotReplaced() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let m = f.manager()
        try m.move(to: f.target)
        let other = f.base.appendingPathComponent("External/Other")
        #expect(
            throws: MobileSyncBackupLocation.Failure.alreadyRelocated(
                target: f.target.standardizedFileURL)
        ) {
            try m.move(to: other)
        }
        #expect(f.isIntact(at: f.target))
    }

    @Test func aTargetInsideTheSourceIsRefused() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        #expect(throws: MobileSyncBackupLocation.Failure.targetInsideSource) {
            try f.manager().move(to: f.root.appendingPathComponent("AAAA-1111/nested"))
        }
    }

    @Test func aCorruptedCopyFailsVerificationAndLeavesOriginals() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let m = f.manager { step in
            guard step == .copied else { return }
            // Flip a manifest file in the staged copy after it was written.
            let staged = try FileManager.default.contentsOfDirectory(atPath: f.target.path)
                .first { $0.hasPrefix(".pathem-staging-") }!
            try Data("tampered".utf8).write(
                to: f.target.appendingPathComponent("\(staged)/AAAA-1111/Manifest.db"))
        }
        #expect(throws: (any Error).self) { try m.move(to: f.target) }
        #expect(f.isIntact(at: f.root) && !f.isSymlink(f.root))
    }

    @Test func activityProbeSeesAnUnfinishedSnapshotAndIgnoresAFinishedOne() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let old = Date().addingTimeInterval(-3600)
        for url in (FileManager.default.subpaths(atPath: f.root.path) ?? []).map({
            f.root.appendingPathComponent($0)
        }) {
            try? FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        #expect(!MobileSyncBackupLocation.looksActive(f.root))
        // A fresh Status.plist that is not finished means a backup is running.
        let status = f.root.appendingPathComponent("AAAA-1111/Status.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["SnapshotState": "new"], format: .xml, options: 0
        )
        .write(to: status)
        #expect(MobileSyncBackupLocation.looksActive(f.root))
    }
}
