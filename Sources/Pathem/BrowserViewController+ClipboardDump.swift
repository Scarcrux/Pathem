#if DEBUG
import AppKit

/// Mission 53.52: dump the pasteboard representations Pathem's Copy writes versus the drag
/// writer, per file type and item count, on PRIVATE pasteboards (the general pasteboard is
/// never touched). No receiver app is involved; this only records what is advertised.
@MainActor
extension BrowserViewController {
    func runClipboardDump() -> Never {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pathem-cbdump-\(UUID())")
        func line(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
        func settle(_ c: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(5)
            repeat {
                if c() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            } while Date() < end
            return c()
        }
        func png(_ type: NSBitmapImageRep.FileType) -> Data {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            return rep.representation(using: type, properties: [:])!
        }
        let pdf = Data(
            "%PDF-1.1\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 72 72]>>endobj\ntrailer<</Root 1 0 R/Size 4>>\n%%EOF\n"
                .utf8)
        // (label, extension, bytes or nil for a folder)
        let kinds: [(String, String, Data?)] = [
            ("png", "png", png(.png)), ("jpeg", "jpg", png(.jpeg)), ("pdf", "pdf", pdf),
            ("text", "txt", Data("hello\n".utf8)),
            ("swift", "swift", Data("let a = 1\n".utf8)), ("folder", "", nil),
        ]
        guard let pane = leftTabs.activePane else {
            line("RESULT: FAIL no pane")
            exit(1)
        }
        setActiveSide(leftTabs, pane: pane)
        var failures = 0
        func types(_ board: NSPasteboard) -> String {
            let top = (board.types ?? []).map(\.rawValue).sorted().joined(separator: ",")
            let items = (board.pasteboardItems ?? []).map {
                "[" + $0.types.map(\.rawValue).sorted().joined(separator: ",") + "]"
            }
            return "top={\(top)} items=\(items.joined())"
        }
        for (label, ext, data) in kinds {
            for count in [1, 2] {
                let dir = root.appendingPathComponent("\(label)\(count)")
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                var urls: [URL] = []
                for n in 0..<count {
                    let name = "sample\(n)" + (ext.isEmpty ? "" : ".\(ext)")
                    let url = dir.appendingPathComponent(name)
                    if let data {
                        try? data.write(to: url)
                    } else {
                        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
                    }
                    urls.append(url)
                }
                let before = pane.debugListingCompletions
                pane.navigate(to: dir)
                guard
                    settle({
                        pane.debugListingCompletions > before && pane.debugEntryCount == count
                    })
                else {
                    line("CBDUMP: FAIL \(label)\(count) listing")
                    failures += 1
                    continue
                }
                pane.debugSelectNames(urls.map(\.lastPathComponent))
                let copyBoard = NSPasteboard(name: .init("pathem.cbdump.copy.\(UUID())"))
                debugFilePasteboard = copyBoard
                writeSelectionToPasteboard(cut: false)
                let dragBoard = NSPasteboard(name: .init("pathem.cbdump.drag.\(UUID())"))
                dragBoard.clearContents()
                dragBoard.writeObjects(urls.map { FileDrag.item(for: $0) })
                FileDrag.addLegacyFilenames(urls, to: dragBoard)
                let copyItems = copyBoard.pasteboardItems?.count ?? 0
                if copyItems != count {
                    line("CBDUMP: FAIL \(label)\(count) copy-wrote-\(copyItems)-items")
                    failures += 1
                }
                line("CBDUMP: \(label)x\(count) COPY \(types(copyBoard))")
                line("CBDUMP: \(label)x\(count) DRAG \(types(dragBoard))")
                copyBoard.releaseGlobally()
                dragBoard.releaseGlobally()
            }
        }
        debugFilePasteboard = nil
        try? fm.removeItem(at: root)
        line("RESULT: \(failures == 0 ? "PASS" : "FAIL") (clipboard dump, \(failures) failures)")
        exit(failures == 0 ? 0 : 1)
    }
}
#endif
