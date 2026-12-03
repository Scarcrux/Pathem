import AppKit
import PathemEngine
import Testing

@testable import Pathem

/// Mission 69: the real list controller pins its Name cell and header while the list scrolls
/// sideways. Offscreen (no window). VM-only like the rest of this target; the app-free geometry
/// and pixel proof, with its planted-unpin controls, is scripts/check_frozen_column.sh.
@MainActor
@Suite(.serialized)
struct FrozenNameColumnTests {
    private func makeList(unpinned: Bool) -> FileListController {
        _ = NSApplication.shared
        let list = FileListController()
        var options = FolderViewOptions.defaults(.default)
        options.columns = [
            "name", "size", "kind", "date", "dateCreated", "dateAccessed", "ext", "dimensions",
            "permissions", "owner", "dateAdded", "tags", "duration", "camera",
        ]
        list.setViewOptions(options)
        list.setEntries(
            (0..<6).map {
                FileEntry(
                    name: "file-\($0).txt", isDirectory: false, size: 1, modificationDate: Date())
            })
        if unpinned { list.debugUnpinFrozenColumn() }
        list.debugLayout(width: 520, height: 300)
        list.tableView.layoutSubtreeIfNeeded()
        return list
    }

    private func nameCellX(_ list: FileListController) -> CGFloat {
        let table = list.tableView
        let row = table.rowView(atRow: 2, makeIfNecessary: true)!
        let cell = row.subviews.first { $0.identifier?.rawValue == "name" }!
        return list.scrollView.convert(cell.frame, from: row).minX
    }

    private func scroll(_ list: FileListController, to x: CGFloat) {
        let clip = list.scrollView.contentView
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.origin.y))
        list.scrollView.reflectScrolledClipView(clip)
        list.repinFrozenColumn()
    }

    @Test func nameCellStaysPinnedWhileScrolledSideways() {
        let list = makeList(unpinned: false)
        let home = nameCellX(list)
        let maxX = list.tableView.frame.width - list.scrollView.contentView.bounds.width
        #expect(maxX > 100, "the fixture must overflow sideways")
        scroll(list, to: maxX)
        #expect(nameCellX(list) <= home + 0.5 && nameCellX(list) >= -1)
        scroll(list, to: 0)
        #expect(abs(nameCellX(list) - home) < 0.5)
    }

    @Test func plantedUnpinMovesTheNameCellAway() {
        let list = makeList(unpinned: true)
        let home = nameCellX(list)
        let maxX = list.tableView.frame.width - list.scrollView.contentView.bounds.width
        scroll(list, to: maxX)
        #expect(
            nameCellX(list) < home - maxX / 2, "known-bad control: without the pin it scrolls away")
    }
}
