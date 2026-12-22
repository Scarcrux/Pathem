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
        // A colorful backdrop behind the list, so a translucent folder background is visible.
        let container = FrozenShotBackdrop(frame: scroll.frame)
        container.addSubview(scroll)
        window.contentView = container
        window.presentForAutomation()
        AutomationActivation.activate()  // a no-op in no-activate mode
        if !AutomationActivation.isNoActivate { _ = settle { window.isKeyWindow } }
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

        func headerClipX() -> CGFloat {
            scroll.subviews.compactMap { $0 as? NSClipView }
                .first { $0.documentView === table.headerView }?.bounds.origin.x ?? -1
        }
        /// Scroll the way a drag of the horizontal scroller does (the scroll view's own action),
        /// then make sure the header clip view followed; a programmatic clip scroll followed by
        /// a layout leaves it at 0 in a window (observed), so that case is fixed up and printed.
        func scrollTo(_ x: CGFloat) {
            let range = max(1, table.frame.width - scroll.contentView.bounds.width)
            if let scroller = scroll.horizontalScroller, let action = scroller.action {
                for _ in 0..<8 where abs(scroll.contentView.bounds.origin.x - x) > 1 {
                    scroller.doubleValue = Double(min(1, max(0, x / range)))
                    NSApp.sendAction(action, to: scroller.target, from: scroller)
                }
            }
            if abs(scroll.contentView.bounds.origin.x - x) > 1 {
                scroll.contentView.scroll(to: NSPoint(x: x, y: scroll.contentView.bounds.origin.y))
                scroll.reflectScrolledClipView(scroll.contentView)
                print("FROZENNAME scroller did not reach x=\(x); used clip scroll")
            }
            _ = settle { true }
            window.displayIfNeeded()
            let tableX = scroll.contentView.bounds.origin.x
            if abs(headerClipX() - tableX) > 1 {
                print(
                    "FROZENNAME header clip at \(headerClipX()) while table clip at \(tableX); syncing by hand"
                )
                scroll.subviews.compactMap { $0 as? NSClipView }
                    .first { $0.documentView === table.headerView }?
                    .setBoundsOrigin(NSPoint(x: tableX, y: 0))
                print(
                    "FROZENNAME header clip set by hand to \(headerClipX()) (a programmatic scroll leaves it behind in a window)"
                )
            }
            list.repinFrozenColumn()
        }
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
            view.mouseDown(with: down)
        }
        /// A mouse-down only runs its tracking loop in a key window; without activation the table
        /// returns at once (observed: the posted mouse-up stays queued). Those checks are vm-only.
        /// A runner that cannot activate the app (the VM runner launches it over SSH through
        /// launchctl asuser, so the window never becomes key) skips them with the key state shown.
        func mouseSkipReason() -> String? {
            if AutomationActivation.isNoActivate { return AutomationActivation.vmOnlyReason }
            if !window.isKeyWindow {
                // Ask once more for the key window (the VM runner launches the app over SSH, so
                // the first activation can lose); a runner that still cannot get it reports it.
                AutomationActivation.present(window)
                AutomationActivation.activate()
                _ = settle { window.isKeyWindow }
            }
            if !window.isKeyWindow { return "window not key (runner cannot activate)" }
            return nil
        }
        /// The VM runner (scripts/vm_e2e_run.sh exports PATHEM_VM_RUNNER=1) exists to run these
        /// checks, so a skip there is a failure. Only the host no-activate run may skip.
        let onVMRunner = ProcessInfo.processInfo.environment["PATHEM_VM_RUNNER"] == "1"
        func vmOnly(_ name: String, _ body: () -> Bool) {
            if let reason = mouseSkipReason() {
                if onVMRunner && !AutomationActivation.isNoActivate {
                    print(
                        "FROZENNAME FAIL \(name) skipped on the VM runner (\(reason)) key=\(window.isKeyWindow)"
                    )
                    check(name, false)
                } else {
                    print("FROZENNAME SKIP \(name) (\(reason)) key=\(window.isKeyWindow)")
                }
            } else {
                check(name, body())
            }
        }
        // Control: the same click delivery selects a row when nothing is scrolled.
        if mouseSkipReason() == nil {
            click(NSPoint(x: 60, y: table.rect(ofRow: 2).midY), in: table)
        }
        vmOnly("frozen-name-click-delivery-control-unscrolled") { table.selectedRow == 2 }
        table.deselectAll(nil)

        scrollTo(maxX)
        let pinned = cellX("name")
        check(
            "frozen-name-cell-stays-at-left-edge-when-scrolled",
            home.name != nil && pinned != nil && pinned! <= home.name! + 0.5 && pinned! >= -1)
        check(
            "frozen-name-other-column-scrolls",
            home.other != nil && cellX(otherID) != nil && cellX(otherID)! < home.other! - maxX / 2)
        let pinnedHeader = headerX(nameIndex)
        // The header's rect is in table coordinates (the header clip follows the table clip in
        // use; a programmatic scroll cannot make it do so, see the print in scrollTo), so the
        // pinned title must sit at the table clip's origin.
        let headerRect = table.headerView.map { $0.headerRect(ofColumn: nameIndex) }
        check(
            "frozen-name-header-rect-pinned-to-clip-origin",
            headerRect != nil
                && abs(headerRect!.minX - scroll.contentView.bounds.origin.x) < 1.5)
        print(
            "FROZENNAME cell=\(pinned.map { "\($0)" } ?? "nil") header=\(pinnedHeader.map { "\($0)" } ?? "nil") home=\(home.name.map { "\($0)" } ?? "nil") maxX=\(maxX)"
        )

        // A click on the pinned Name cell must select its row (not whatever column lies under it).
        let rowRect = table.rect(ofRow: 4)
        let pinnedPoint = NSPoint(x: scroll.contentView.bounds.origin.x + 60, y: rowRect.midY)
        if mouseSkipReason() == nil { click(pinnedPoint, in: table) }
        print(
            "FROZENNAME click selectedRow=\(table.selectedRow) key=\(window.isKeyWindow) rowRect=\(rowRect) clip=\(scroll.contentView.bounds)"
        )
        vmOnly("frozen-name-click-selects-row") { settle { table.selectedRow == 4 } }
        check("frozen-name-pinned-point-row", table.row(at: pinnedPoint) == 4)
        table.selectRowIndexes([4], byExtendingSelection: false)
        check(
            "frozen-name-click-maps-to-name-column",
            table.column(at: pinnedPoint) == nameIndex)

        // Keyboard navigation keeps the pin.
        window.makeFirstResponder(table)
        if let down = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
            isARepeat: false, keyCode: 125)
        {
            table.keyDown(with: down)
        }
        check("frozen-name-arrow-moves-selection", settle { table.selectedRow == 5 })
        let navigatedNameX = cellX("name", row: 5)
        print(
            "FROZENNAME navigation selectedRow=\(table.selectedRow) expectedNameX=\(String(describing: pinned)) "
                + "actualNameX=\(String(describing: navigatedNameX)) tableClipX=\(scroll.contentView.bounds.origin.x) "
                + "headerClipX=\(headerClipX()) key=\(window.isKeyWindow)")
        // Selection can update before AppKit lays out the newly selected row.
        let pinSettled = settle {
            guard let pinned, let currentNameX = cellX("name", row: 5) else { return false }
            return abs(currentNameX - pinned) < 1
        }
        print(
            "FROZENNAME navigation settledNameX=\(String(describing: cellX("name", row: 5))) "
                + "tableClipX=\(scroll.contentView.bounds.origin.x)")
        check("frozen-name-pin-kept-after-navigation", pinSettled)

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
            let headerSkip = mouseSkipReason()
            if headerSkip == nil {
                click(NSPoint(x: titleRect.minX + 30, y: titleRect.midY), in: header)
            }
            let after = table.sortDescriptors.first
            vmOnly("frozen-name-header-click-sorts-by-name") {
                after?.key == "name"
                    && (before?.key != "name" || before?.ascending != after?.ascending)
            }
            let resizeRect = header.headerRect(ofColumn: nameIndex)
            let beforeResizeTableX = scroll.contentView.bounds.origin.x
            let beforeResizeHeaderX = headerClipX()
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
            // Name flexes to fill the pane (fitColumns), so the width is normalized again right
            // after a drag; what the pinned header must do is drive the column while dragging.
            var widest = startWidth
            let observer = NotificationCenter.default.addObserver(
                forName: NSTableView.columnDidResizeNotification, object: table, queue: nil
            ) { _ in MainActor.assumeIsolated { widest = max(widest, column.width) } }
            defer { NotificationCenter.default.removeObserver(observer) }
            if headerSkip == nil, let down = drag(.leftMouseDown, edge),
                let move = drag(.leftMouseDragged, NSPoint(x: edge.x + 20, y: edge.y)),
                let up = drag(.leftMouseUp, NSPoint(x: edge.x + 20, y: edge.y))
            {
                NSApp.postEvent(move, atStart: false)
                NSApp.postEvent(up, atStart: false)
                header.mouseDown(with: down)
            }
            print(
                "FROZENNAME resize edge=\(edge) titleRect=\(titleRect) currentRect=\(resizeRect) "
                    + "tableClipX=\(beforeResizeTableX) headerClipX=\(beforeResizeHeaderX) "
                    + "startWidth=\(startWidth) widest=\(widest) finalWidth=\(column.width) key=\(window.isKeyWindow)"
            )
            vmOnly("frozen-name-header-edge-drag-resizes") { abs(widest - startWidth - 20) < 2 }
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

        if let shots = ProcessInfo.processInfo.environment["PATHEM_FROZEN_NAME_SHOTS"] {
            renderFrozenShots(
                to: URL(fileURLWithPath: shots), list: list, window: window, container: container,
                maxX: maxX, settle: settle)
        }

        // Back at the left edge nothing is displaced.
        scrollTo(0)
        check(
            "frozen-name-natural-when-unscrolled",
            cellX("name").map { abs($0 - (home.name ?? 0)) < 1 } ?? false)
    }
}

extension BrowserViewController {
    /// In-process renders of the scrolled list for the owner: striped and unstriped rows, light and
    /// dark, a translucent folder background, all with the header scrolled. Drawn with
    /// cacheDisplay, so nothing here needs the window to be key or visible.
    fileprivate func renderFrozenShots(
        to dir: URL, list: FileListController, window: NSWindow, container: NSView, maxX: CGFloat,
        settle: (() -> Bool) -> Bool
    ) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let variants: [(name: String, dark: Bool, background: NSColor?)] = [
            ("light-striped", false, nil),
            ("dark-striped", true, nil),
            ("light-unstriped", false, NSColor.white),
            ("dark-unstriped", true, NSColor(white: 0.12, alpha: 1)),
            ("light-translucent-folder-background", false, NSColor.black.withAlphaComponent(0.001)),
            ("dark-translucent-folder-background", true, NSColor.black.withAlphaComponent(0.001)),
        ]
        let scroll = list.scrollView
        for variant in variants {
            window.appearance = NSAppearance(named: variant.dark ? .darkAqua : .aqua)
            list.setBackgroundColor(variant.background)
            list.tableView.selectRowIndexes([3], byExtendingSelection: false)
            container.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: NSPoint(x: maxX, y: scroll.contentView.bounds.origin.y))
            scroll.reflectScrolledClipView(scroll.contentView)
            _ = settle { true }
            list.repinFrozenColumn()
            scroll.subviews.compactMap { $0 as? NSClipView }
                .first { $0.documentView === list.tableView.headerView }?
                .setBoundsOrigin(NSPoint(x: maxX, y: 0))
            list.tableView.headerView?.needsDisplay = true
            window.displayIfNeeded()
            container.displayIfNeeded()
            guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else {
                continue
            }
            container.cacheDisplay(in: container.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("\(variant.name).png"))
                print("FROZENNAME shot \(variant.name)")
            }
        }
        window.appearance = nil
        list.setBackgroundColor(nil)
    }
}

/// The backdrop for the translucent-background render: diagonal color bands.
final class FrozenShotBackdrop: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let colors: [NSColor] = [.systemTeal, .systemPink, .systemYellow, .systemPurple]
        let band = bounds.width / 8
        for index in 0..<8 {
            colors[index % colors.count].setFill()
            NSRect(x: CGFloat(index) * band, y: 0, width: band, height: bounds.height).fill()
        }
    }
}
#endif
