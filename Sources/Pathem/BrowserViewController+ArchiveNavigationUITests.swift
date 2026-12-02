#if DEBUG
import AppKit
import PathemEngine

@MainActor
private final class ArchiveExtractionGate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var mounts: [URL] = []
    var count: Int { waiting.count }
    func extract(to mount: URL) async throws {
        mounts.append(mount)
        await withCheckedContinuation { waiting.append($0) }
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: mount.appendingPathComponent("inside.txt"))
    }
    func release() {
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().resume()
    }
}

extension BrowserViewController {
    /// A delayed archive extraction that resumes after the pane navigated away must not pull the
    /// pane back into the archive and must discard its scratch output. A same-origin control must
    /// still mount.
    func checkDelayedArchiveNavigation(
        root: URL, check: (String, Bool) -> Void, settle: (() -> Bool) -> Bool
    ) {
        guard let pane = leftTabs.activePane else {
            check("archive-fixture-pane", false)
            return
        }
        let fm = FileManager.default
        let origin = root.appendingPathComponent("origin", isDirectory: true)
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        let archive = origin.appendingPathComponent("fixture.zip")
        do {
            for folder in [origin, elsewhere] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try Data("not extracted".utf8).write(to: archive)
        } catch {
            check("archive-fixture-setup", false)
            return
        }
        let gate = ArchiveExtractionGate()
        debugArchiveExtractor = { _, mount in try await gate.extract(to: mount) }
        defer { debugArchiveExtractor = nil }
        setActiveSide(leftTabs, pane: pane)

        func gotoOrigin() -> Bool {
            pane.navigate(to: origin)
            return settle { pane.currentURL.standardizedFileURL == origin.standardizedFileURL }
        }
        check("archive-origin-delivered", gotoOrigin())
        browseArchive(archive, in: pane, origin: origin)
        check("archive-stale-extraction-held", settle { gate.count == 1 })
        pane.navigate(to: elsewhere)
        check(
            "archive-navigation-delivered",
            settle { pane.currentURL.standardizedFileURL == elsewhere.standardizedFileURL })
        gate.release()
        let staleMount = gate.mounts.last
        check(
            "archive-stale-scratch-discarded",
            settle {
                staleMount.map { !fm.fileExists(atPath: $0.deletingLastPathComponent().path) }
                    ?? false
            })
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        print(
            "ARCHIVE FIXTURE: stale inArchive=\(pane.debugIsInArchive) current=\(pane.currentURL.lastPathComponent)"
        )
        check("archive-stale-did-not-mount", !pane.debugIsInArchive)
        check(
            "archive-stale-stayed-on-destination",
            pane.currentURL.standardizedFileURL == elsewhere.standardizedFileURL)

        check("archive-control-origin-delivered", gotoOrigin())
        browseArchive(archive, in: pane, origin: origin)
        check("archive-control-extraction-held", settle { gate.count == 1 })
        gate.release()
        check("archive-same-origin-mounted", settle { pane.debugIsInArchive })
    }
}
#endif
