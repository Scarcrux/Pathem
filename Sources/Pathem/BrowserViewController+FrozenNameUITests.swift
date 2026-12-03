#if DEBUG
import AppKit
import PathemEngine

/// Mission 69: the Name column stays pinned at the left edge of a List that scrolls sideways,
/// with its header, and everything that touches the Name column keeps working. Runs a real
/// `FileListController` in a real (never-key) window so layer compositing, the header clip view
/// and AppKit's own event dispatch are involved. The offscreen geometry and pixel proof is
/// scripts/check_frozen_column.sh; this suite covers what that cannot (window, live header sync,
/// mouse delivery, inline rename, sort click, resize drag).
///
/// Controls: `PATHEM_FROZEN_NAME_PLANT=unpin` switches the pin off (rows and header), and the
/// position checks must then fail.
extension BrowserViewController {
    func checkFrozenNameColumn(
        root: URL, check: (String, Bool) -> Void, settle: (() -> Bool) -> Bool
    ) {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let names = (0..<8).map { "frozen-\($0).txt" }
        for name in names {
            fm.createFile(atPath: root.appendingPathComponent(name).path, contents: Data(name.utf8))
        }
        let list = FileListController()
        list.directoryURL = root
        var options = FolderViewOptions.defaults(.default)
        options.columns = [
            "name", "size", "kind", "date", "dateCreated", "dateAccessed", "ext", "dimensions",
            "permissions", "owner", "dateAdded", "tags", "duration", "camera",
        ]
        list.setViewOptions(options)
        list.setEntries(
            names.map {
                FileEntry(name: $0, isDirectory: false, size: 9, modificationDate: Date())
            })
        let planted = ProcessInfo.processInfo.environment["PATHEM_FROZEN_NAME_PLANT"] == "unpin"
        if planted { list.debugUnpinFrozenColumn() }
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 520, height: 300),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = list.scrollView
        scroll.frame = NSRect(x: 0, y: 0, width: 520, height: 300)
        window.contentView = scroll
        window.presentForAutomation()
        defer { window.orderOut(nil) }
        let table = list.tableView
        scroll.layoutSubtreeIfNeeded()
        let nameIndex = table.column(withIdentifier: FileListController.frozenNameColumnID)
        let others = table.tableColumns.indices.filter {
            $0 != nameIndex && !table.tableColumns[$0].isHidden
        }
        func cellX(_ id: String, row: Int = 2) -> CGFloat? {
            guard let rowView = table.rowView(atRow: row, makeIfNecessary: true),
                let cell = rowView.subviews.first(where: { $0.identifier?.rawValue == id })
            else { return nil }
            return scroll.convert(cell.frame, from: rowView).minX
        }
        func headerX(_ column: Int) -> CGFloat? {
            guard let header = table.headerView else { return nil }
            return scroll.convert(header.headerRect(ofColumn: column), from: header).minX
        }
        let otherID = table.tableColumns[others.last ?? 1].identifier.rawValue
        let home = (name: cellX("name"), other: cellX(otherID), header: headerX(nameIndex))
        let maxX = max(0, table.frame.width - scroll.contentView.bounds.width)
        check("frozen-name-list-overflows-sideways", maxX > 100)

        func scrollTo(_ x: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: x, y: scroll.contentView.bounds.origin.y))
            scroll.reflectScrolledClipView(scroll.contentView)
            _ = settle { true }
            window.displayIfNeeded()
        }
        scrollTo(maxX)
        let pinned = cellX("name")
        check(
            "frozen-name-cell-stays-at-left-edge-when-scrolled",
            home.name != nil && pinned != nil && pinned! <= home.name! + 0.5 && pinned! >= -1)
        check(
            "frozen-name-other-column-scrolls",
            home.other != nil && cellX(otherID) != nil && cellX(otherID)! < home.other! - maxX / 2)
        let pinnedHeader = headerX(nameIndex)
        check(
            "frozen-name-header-stays-at-left-edge-live-clip",
            pinnedHeader != nil && abs(pinnedHeader! - 0) < 1.5)
        print(
            "FROZENNAME cell=\(pinned.map { "\($0)" } ?? "nil") header=\(pinnedHeader.map { "\($0)" } ?? "nil") home=\(home.name.map { "\($0)" } ?? "nil") maxX=\(maxX)"
        )

        // Mouse delivery through AppKit's own dispatch: post the mouse-up first so the
        // tracking loops inside mouseDown return.
        func click(_ point: NSPoint, in view: NSView, count: Int = 1) {
            let inWindow = view.convert(point, to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(
                    with: type, location: inWindow, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: count, pressure: 1)
            }
            guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
            NSApp.postEvent(up, atStart: false)
            window.sendEvent(down)
        }
        // A click on the pinned Name cell must select its row (not whatever column lies under it).
        let rowRect = table.rect(ofRow: 4)
        let pinnedPoint = NSPoint(x: scroll.contentView.bounds.origin.x + 60, y: rowRect.midY)
        click(pinnedPoint, in: table)
        check("frozen-name-click-selects-row", settle { table.selectedRow == 4 })
        check(
            "frozen-name-click-maps-to-name-column",
            table.column(at: pinnedPoint) == nameIndex)

        // Keyboard navigation keeps the pin.
        table.moveDown(nil)
        check("frozen-name-arrow-moves-selection", settle { table.selectedRow == 5 })
        check(
            "frozen-name-pin-kept-after-navigation",
            cellX("name", row: 5).map { abs($0 - (pinned ?? 0)) < 1 } ?? false)

        // Inline rename keeps its editor in the pinned cell, also while scrolling further.
        table.selectRowIndexes([3], byExtendingSelection: false)
        check("frozen-name-inline-rename-starts", list.beginInlineRename())
        let editor = table.window?.firstResponder as? NSText
        check("frozen-name-inline-editor-focused", editor != nil)
        scrollTo(maxX / 2)
        scrollTo(maxX)
        check(
            "frozen-name-inline-editor-survives-scroll",
            (table.window?.firstResponder as? NSText) != nil
                && cellX("name", row: 3).map { abs($0 - (pinned ?? 0)) < 1 } ?? false)
        list.cancelInlineEdit()

        // Drag source: the writer for a pinned row is a real file URL.
        let writer = list.tableView(table, pasteboardWriterForRow: 2)
        check("frozen-name-drag-source-writer", writer != nil)

        // Header: clicking the pinned title sorts by Name, dragging its right edge resizes.
        if let header = table.headerView, nameIndex >= 0 {
            let titleRect = header.headerRect(ofColumn: nameIndex)
            let before = table.sortDescriptors.first
            click(NSPoint(x: titleRect.minX + 30, y: titleRect.midY), in: header)
            let after = table.sortDescriptors.first
            check(
                "frozen-name-header-click-sorts-by-name",
                after?.key == "name"
                    && (before?.key != "name" || before?.ascending != after?.ascending))
            let column = table.tableColumns[nameIndex]
            let startWidth = column.width
            let edge = NSPoint(x: titleRect.maxX - 2, y: titleRect.midY)
            func drag(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
                NSEvent.mouseEvent(
                    with: type, location: header.convert(p, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1)
            }
            if let down = drag(.leftMouseDown, edge),
                let move = drag(.leftMouseDragged, NSPoint(x: edge.x + 20, y: edge.y)),
                let up = drag(.leftMouseUp, NSPoint(x: edge.x + 20, y: edge.y))
            {
                NSApp.postEvent(move, atStart: false)
                NSApp.postEvent(up, atStart: false)
                window.sendEvent(down)
            }
            check(
                "frozen-name-header-edge-drag-resizes",
                abs(column.width - startWidth - 20) < 2 || column.width > startWidth + 10)
        }

        // Reordering another column keeps the pin.
        if others.count >= 2 {
            table.moveColumn(others[0], toColumn: others[1])
            _ = settle { true }
            scrollTo(maxX)
            check(
                "frozen-name-pin-kept-after-column-reorder",
                cellX("name").map { abs($0 - (pinned ?? 0)) < 1 } ?? false)
        }

        // Back at the left edge nothing is displaced.
        scrollTo(0)
        check(
            "frozen-name-natural-when-unscrolled",
            cellX("name").map { abs($0 - (home.name ?? 0)) < 1 } ?? false)
    }
}
#endif
