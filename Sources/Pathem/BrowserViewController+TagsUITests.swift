#if DEBUG
import AppKit
import PathemEngine

/// F4 Tags verification harness (PATHEM_TAGS_UI_TEST=1). Criteria are preregistered in
/// docs/TAGS_UI_VERIFICATION.md. Disk truth comes from a separate `xattr` process, never from
/// `FileTags`. Runs in the VM only; it presents real sheets and a real Settings window.
@MainActor
extension BrowserViewController {
    func runTagsUIAutomation() -> Never {
        let env = ProcessInfo.processInfo.environment
        let outDir = env["PATHEM_TAGS_UI_OUT"] ?? NSTemporaryDirectory()
        var checks: [(String, Bool?)] = []  // nil = SKIP
        func check(_ name: String, _ ok: Bool?, _ detail: String = "") {
            checks.append((name, ok))
            let word = ok == nil ? "SKIP" : (ok! ? "PASS" : "FAIL")
            FileHandle.standardOutput.write(Data("TAGSUI: \(word) \(name) \(detail)\n".utf8))
        }
        var scratchRoot: URL?
        func finish() -> Never {
            if let scratchRoot { try? FileManager.default.removeItem(at: scratchRoot) }
            let failed = checks.filter { $0.1 == false }.count
            let passed = checks.filter { $0.1 == true }.count
            let skipped = checks.filter { $0.1 == nil }.count
            print(
                "RESULT: \(failed == 0 ? "PASS" : "FAIL") (\(passed) passed, \(skipped) skipped, \(failed) failed)"
            )
            exit(failed == 0 ? 0 : 1)
        }
        func settle(_ seconds: Double = 5, _ condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            repeat {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            } while Date() < end
            return condition()
        }
        func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        // MARK: Oracle (a separate process; not FileTags)
        func oracle(_ url: URL) -> [String] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [
                "-c",
                "/usr/bin/xattr -px com.apple.metadata:_kMDItemUserTags \"$1\" 2>/dev/null | /usr/bin/xxd -r -p | /usr/bin/plutil -convert json -o - - 2>/dev/null",
                "sh", url.path,
            ]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return ["<oracle failed to run>"] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard !data.isEmpty,
                let list = (try? JSONSerialization.jsonObject(with: data)) as? [String]
            else { return [] }
            return list
        }

        // MARK: View helpers
        func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
        func find<T: NSView>(_ type: T.Type, id: String, in root: NSView) -> T? {
            descendants(root).compactMap { $0 as? T }.first { $0.accessibilityIdentifier() == id }
        }
        func labels(in root: NSView) -> [String] {
            descendants(root).compactMap { ($0 as? NSTextField)?.stringValue }.filter {
                !$0.isEmpty
            }
        }
        func waitSheet(on window: NSWindow) -> NSWindow? {
            _ = settle(5) { window.attachedSheet != nil }
            pump(0.15)
            return window.attachedSheet
        }
        func closeSheet(_ sheet: NSWindow, button title: String) {
            if let content = sheet.contentView,
                let button = descendants(content).compactMap({ $0 as? NSButton }).first(where: {
                    $0.title == title
                })
            {
                button.performClick(nil)
            }
            _ = settle(3) { sheet.sheetParent == nil }
            pump(0.1)
        }
        func render(_ view: NSView, to name: String) {
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: outDir + "/" + name + ".png"))
            }
        }

        // Demo initial tabs are delivered asynchronously; wait for the production delivery.
        _ = settle(8) { view.window != nil && leftTabs.activePane != nil }
        guard let window = view.window, let pane = leftTabs.activePane else {
            check("window-and-pane", false)
            finish()
        }
        let fm = FileManager.default
        // Indexed location (home) so the real Spotlight leg can find fixtures; temp is not indexed.
        let root = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("pathem-tags-ui-\(UUID().uuidString.prefix(8))")
        let a = root.appendingPathComponent("a.txt")
        let b = root.appendingPathComponent("b.txt")
        let c = root.appendingPathComponent("c.txt")
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            for url in [a, b, c] { try "x".write(to: url, atomically: true, encoding: .utf8) }
        } catch {
            check("fixture-created", false, error.localizedDescription)
            finish()
        }
        scratchRoot = root
        // Leftovers from an earlier aborted run would answer Spotlight queries for the wrong file.
        if let stale = try? fm.contentsOfDirectory(atPath: NSHomeDirectory()) {
            for name in stale
            where name.hasPrefix("pathem-tags-ui-") && name != root.lastPathComponent {
                try? fm.removeItem(atPath: NSHomeDirectory() + "/" + name)
            }
        }
        window.setContentSize(NSSize(width: 1400, height: 860))
        window.presentForAutomation()
        pane.navigate(to: root)
        check("fixtures-delivered", settle { pane.debugEntryCount == 3 })

        // P3 oracle self-check
        check("P3-oracle-untagged-reads-empty", oracle(c).isEmpty)
        try? FileTags.setTags([FileTag(name: "Probe", color: .blue)], on: c)
        check("P3-oracle-reads-real-tag", oracle(c) == ["Probe\n4"], "\(oracle(c))")
        check("P3-oracle-wrong-expectation-differs", oracle(c) != ["Probe\n5"])
        try? FileTags.setTags([], on: c)
        check("P3-oracle-cleared", oracle(c).isEmpty)

        func contextMenu() -> NSMenu? {
            func found(in v: NSView) -> NSMenu? {
                if let m = v.menu,
                    m.items.contains(where: { $0.representedObject as? String == "files.open" })
                {
                    return m
                }
                return v.subviews.compactMap { found(in: $0) }.first
            }
            window.makeFirstResponder(pane.keyView)
            return found(in: pane.containerView)
        }
        func tagsSubmenu() -> NSMenu? {
            guard let menu = contextMenu() else { return nil }
            menu.delegate?.menuNeedsUpdate?(menu)
            guard
                let item = menu.items.first(where: { $0.representedObject as? String == "@tags" }),
                let sub = item.submenu
            else { return nil }
            sub.delegate?.menuNeedsUpdate?(sub)
            return sub
        }
        func removeSubmenu(_ tags: NSMenu) -> NSMenu? {
            let item = tags.items.first {
                $0.submenu?.identifier == FileContextMenuController.removeTagMenuID
            }
            if let sub = item?.submenu { sub.delegate?.menuNeedsUpdate?(sub) }
            return item?.submenu
        }

        // MARK: A. New Tag
        pane.debugSelectNames(["a.txt", "b.txt"])
        pump(0.2)
        check("A0-selection", Set(pane.selectedEntries.map(\.name)) == ["a.txt", "b.txt"])
        commands.perform("tags.new")
        if let sheet = waitSheet(on: window), let content = sheet.contentView {
            let field = find(NSTextField.self, id: "pathem.tagDialog.name", in: content)
            let popup = find(NSPopUpButton.self, id: "pathem.tagDialog.color", in: content)
            check(
                "A1-sheet-has-name-and-eight-colors", field != nil && popup?.numberOfItems == 8,
                "items=\(popup?.numberOfItems ?? -1)")
            render(content, to: "new-tag-sheet")
            // A5 first: a blank name writes nothing and says why.
            field?.stringValue = "   "
            closeSheet(sheet, button: "OK")
            if let info = waitSheet(on: window), let infoContent = info.contentView {
                let text = labels(in: infoContent).joined(separator: " | ")
                check("A5-blank-name-explained", text.contains("can’t be empty"), text)
                closeSheet(info, button: "OK")
            } else {
                check("A5-blank-name-explained", false, "no message sheet")
            }
            check(
                "A5-blank-name-writes-nothing",
                oracle(a).isEmpty && oracle(b).isEmpty && oracle(c).isEmpty)
        } else {
            check("A1-sheet-has-name-and-eight-colors", false, "no sheet appeared")
        }
        // Real run with a valid name.
        commands.perform("tags.new")
        if let sheet = waitSheet(on: window), let content = sheet.contentView {
            find(NSTextField.self, id: "pathem.tagDialog.name", in: content)?.stringValue =
                "Quarterly Review"
            if let popup = find(NSPopUpButton.self, id: "pathem.tagDialog.color", in: content) {
                popup.selectItem(withTitle: TagColors.label(.purple))
            }
            closeSheet(sheet, button: "OK")
        }
        let wrote = settle {
            oracle(a) == ["Quarterly Review\n3"] && oracle(b) == ["Quarterly Review\n3"]
        }
        check("A2-both-files-carry-name-and-purple", wrote, "a=\(oracle(a)) b=\(oracle(b))")
        check("A2-unselected-file-untouched", oracle(c).isEmpty, "c=\(oracle(c))")
        check(
            "A3-in-tag-list",
            prefs.tagList.labels.contains { $0.name == "Quarterly Review" && $0.color == .purple })
        let saved = ConfigStore.load(Preferences.self, from: Self.preferencesURL)
        check(
            "A3-saved-to-prefs-file",
            saved?.tagList.labels.contains { $0.name == "Quarterly Review" } == true)
        pump(0.3)
        var tags = tagsSubmenu()
        check("A4-menu-built", tags != nil)
        if let tags {
            let item = tags.items.first { $0.title == "Quarterly Review" }
            check(
                "A4-menu-lists-the-tag-checked", item?.state == .on,
                "state=\(String(describing: item?.state))")
            check(
                "A4-menu-has-new-tag",
                tags.items.contains { $0.representedObject as? String == "tags.new" })
            check("A4-menu-has-remove-submenu", removeSubmenu(tags) != nil)
        }

        func fileLabelMenu() -> NSMenu? {
            guard
                let file = NSApp.mainMenu?.items.first(where: {
                    $0.submenu?.title == L("menu.file", "File")
                })?
                .submenu
            else { return nil }
            return file.items.first { $0.submenu?.title == "Label" }?.submenu
        }
        if let label = fileLabelMenu() {
            label.delegate?.menuNeedsUpdate?(label)
            check(
                "A6-file-label-menu-lists-the-tag",
                label.items.contains { $0.title == "Quarterly Review" },
                "\(label.items.map(\.title))")
        } else {
            check("A6-file-label-menu-lists-the-tag", false, "File > Label menu not found")
        }

        // MARK: B. Remove Tag
        try? FileTags.apply(FileTag(name: "Home", color: .blue), on: b)
        pump(0.2)
        tags = tagsSubmenu()
        if let tags, let remove = removeSubmenu(tags) {
            let titles = remove.items.map(\.title)
            check(
                "B1-remove-lists-the-union",
                Set(titles) == ["Quarterly Review", "Home"] && titles.count == 2,
                "\(titles)")
            if let item = remove.items.first(where: { $0.title == "Quarterly Review" }) {
                // The window is not key in the VM harness, so NSApp.sendAction(to: nil) has no
                // chain to walk. Walk the real responder chain from the list view instead: the
                // same lookup AppKit does for a menu click.
                var responder: NSResponder? = pane.keyView
                while let current = responder, !current.responds(to: item.action!) {
                    responder = current.nextResponder
                }
                check(
                    "B2-dispatch-chain-has-target", responder != nil,
                    "target=\(String(describing: responder.map { type(of: $0) }))")
                if let responder { _ = responder.perform(item.action!, with: item) }
            }
        } else {
            check("B1-remove-lists-the-union", false, "no remove submenu")
        }
        pump(0.3)
        check(
            "B2-removed-from-both-keeps-home",
            settle { oracle(a).isEmpty && oracle(b) == ["Home\n4"] },
            "a=\(oracle(a)) b=\(oracle(b))")
        pane.debugSelectNames(["c.txt"])
        pump(0.2)
        if let tags = tagsSubmenu(), let remove = removeSubmenu(tags) {
            check(
                "B1-no-tags-placeholder-disabled",
                remove.items.count == 1 && remove.items[0].title == "No Tags"
                    && !remove.items[0].isEnabled,
                "\(remove.items.map(\.title))")
        }

        // Menu contents render (custom drawing of the real NSMenu items; AppKit's own menu window
        // is not capturable in-process). Labeled as such in the review folder.
        pane.debugSelectNames(["a.txt", "b.txt"])
        try? FileTags.apply(FileTag(name: "Quarterly Review", color: .purple), on: a)
        try? FileTags.apply(FileTag(name: "Quarterly Review", color: .purple), on: b)
        pump(0.3)
        if let tags = tagsSubmenu() {
            render(
                TagsMenuSnapshot(menu: tags, title: "Tags submenu (selection a.txt, b.txt)"),
                to: "tags-menu-contents")
            if let remove = removeSubmenu(tags) {
                render(
                    TagsMenuSnapshot(menu: remove, title: "Remove Tag submenu"),
                    to: "remove-tag-menu-contents")
            }
        }
        render(window.contentView!, to: "main-window")

        // MARK: C. Settings > Labels editor
        var latest = prefs
        var changes = 0
        let settingsWindow = settings.debugPresentLabels(prefs: prefs) { updated in
            latest = updated
            changes += 1
        }
        pump(0.5)
        guard
            let editorView = settingsWindow.contentView.flatMap({ v in
                descendants(v).first { $0.accessibilityIdentifier() == "pathem.tagListEditor" }
            })
        else {
            check("C1-editor-present", false, "Labels pane has no tag list editor")
            finish()
        }
        let table = find(NSTableView.self, id: "pathem.tagListTable", in: editorView)
        check(
            "C1-editor-rows-match-list", table?.numberOfRows == prefs.tagList.labels.count,
            "rows=\(table?.numberOfRows ?? -1) list=\(prefs.tagList.labels.count)")
        render(settingsWindow.contentView!, to: "settings-labels-pane")

        func pressEditor(_ id: String) {
            find(NSButton.self, id: id, in: editorView)?.performClick(nil)
        }
        func fillSheet(name: String, color: FileTag.Color) -> Bool {
            guard let sheet = waitSheet(on: settingsWindow), let content = sheet.contentView else {
                return false
            }
            find(NSTextField.self, id: "pathem.tagDialog.name", in: content)?.stringValue = name
            find(NSPopUpButton.self, id: "pathem.tagDialog.color", in: content)?
                .selectItem(withTitle: TagColors.label(color))
            if name == "Projects" { render(content, to: "edit-tag-sheet-add") }
            closeSheet(sheet, button: "OK")
            return true
        }
        func readReport() -> String? {
            guard let sheet = waitSheet(on: settingsWindow), let content = sheet.contentView else {
                return nil
            }
            let text = labels(in: content).joined(separator: " | ")
            render(content, to: "report-alert-\(reportCount)")
            reportCount += 1
            closeSheet(sheet, button: "OK")
            return text
        }
        pressEditor("pathem.tagList.add")
        check("C2-add-sheet", fillSheet(name: "Projects", color: .orange))
        check(
            "C2-row-added-and-handler-called",
            settle { table?.numberOfRows == prefs.tagList.labels.count + 1 } && changes >= 1
                && latest.tagList.labels.contains { $0.name == "Projects" && $0.color == .orange },
            "changes=\(changes)")
        let projectsRow = latest.tagList.labels.firstIndex { $0.name == "Projects" } ?? -1
        table?.selectRowIndexes(IndexSet(integer: projectsRow), byExtendingSelection: false)

        // D. Unavailable index (injected) for rename: the file must stay byte-identical.
        struct Off: TagIndex {
            func urls(taggedWith name: String) -> TagIndexResult { .unavailable(reason: "off") }
        }
        try? FileTags.apply(FileTag(name: "Projects", color: .orange), on: c)
        TagListEditorController.debugIndexOverride = Off()
        // Rebuild the pane so the editor picks up the override.
        let settingsWindow2 = settings.debugPresentLabels(prefs: latest) { updated in
            latest = updated
            changes += 1
        }
        pump(0.5)
        guard
            let editorView2 = settingsWindow2.contentView.flatMap({ v in
                descendants(v).first { $0.accessibilityIdentifier() == "pathem.tagListEditor" }
            }), let table2 = find(NSTableView.self, id: "pathem.tagListTable", in: editorView2)
        else {
            check("D1-editor-rebuilt", false)
            finish()
        }
        func press2(_ id: String) {
            find(NSButton.self, id: id, in: editorView2)?.performClick(nil)
        }
        func fill2(name: String, color: FileTag.Color) -> Bool {
            guard let sheet = waitSheet(on: settingsWindow2), let content = sheet.contentView else {
                return false
            }
            find(NSTextField.self, id: "pathem.tagDialog.name", in: content)?.stringValue = name
            find(NSPopUpButton.self, id: "pathem.tagDialog.color", in: content)?
                .selectItem(withTitle: TagColors.label(color))
            closeSheet(sheet, button: "OK")
            return true
        }
        func report2() -> String? {
            guard let sheet = waitSheet(on: settingsWindow2), let content = sheet.contentView else {
                return nil
            }
            let text = labels(in: content).joined(separator: " | ")
            render(content, to: "report-alert-\(reportCount)")
            reportCount += 1
            closeSheet(sheet, button: "OK")
            return text
        }
        let row2 = latest.tagList.labels.firstIndex { $0.name == "Projects" } ?? -1
        table2.selectRowIndexes(IndexSet(integer: row2), byExtendingSelection: false)
        press2("pathem.tagList.edit")
        check("C3-edit-sheet", fill2(name: "Projects 2026", color: .green))
        let unavailableText = report2() ?? ""
        check(
            "D1-unavailable-says-not-changed",
            unavailableText.contains("were not changed")
                && unavailableText.contains("list was updated"),
            unavailableText)
        check("D1-file-untouched-by-oracle", oracle(c) == ["Projects\n7"], "c=\(oracle(c))")
        check(
            "C3-list-renamed-recolored",
            latest.tagList.labels.contains { $0.name == "Projects 2026" && $0.color == .green }
                && !latest.tagList.labels.contains { $0.name == "Projects" })
        // Delete with the index off: same honesty.
        let row3 = latest.tagList.labels.firstIndex { $0.name == "Projects 2026" } ?? -1
        table2.selectRowIndexes(IndexSet(integer: row3), byExtendingSelection: false)
        press2("pathem.tagList.remove")
        let deleteText = report2() ?? ""
        check(
            "D1-delete-unavailable-says-not-changed", deleteText.contains("were not changed"),
            deleteText)
        check("C4-row-removed", !latest.tagList.labels.contains { $0.name == "Projects 2026" })
        check("D1-delete-leaves-file", oracle(c) == ["Projects\n7"], "c=\(oracle(c))")

        // MARK: E. Real Spotlight in the guest (clean run only; the planted-bug runs skip it)
        if env["PATHEM_TAGS_UI_INJECT"] != nil { finish() }
        TagListEditorController.debugIndexOverride = nil
        let probe = SpotlightTagIndex()
        try? FileTags.setTags([FileTag(name: "SpotProbe", color: .red)], on: c)
        // Spotlight answers can flap while it re-indexes a rewritten file, so require the fixture
        // in four consecutive answers two seconds apart before running a real operation.
        func stablyFound(_ tag: String, timeout: Double) -> Bool {
            let end = Date().addingTimeInterval(timeout)
            var streak = 0
            while Date() < end {
                if case .files(let found) = probe.urls(taggedWith: tag),
                    found.contains(where: {
                        $0.resolvingSymlinksInPath().path == c.resolvingSymlinksInPath().path
                    })
                {
                    streak += 1
                    if streak >= 4 { return true }
                } else {
                    streak = 0
                }
                pump(2)
            }
            return false
        }
        let indexed = stablyFound("SpotProbe", timeout: 120)
        if !indexed {
            check(
                "E1-real-spotlight", nil,
                "mdfind did not return the tagged fixture within 90 s (index state: \(probe.urls(taggedWith: "SpotProbe")))"
            )
        } else {
            let settingsWindow3 = settings.debugPresentLabels(prefs: latest) { updated in
                latest = updated
            }
            pump(0.5)
            if let editorView3 = settingsWindow3.contentView.flatMap({ v in
                descendants(v).first { $0.accessibilityIdentifier() == "pathem.tagListEditor" }
            }), let table3 = find(NSTableView.self, id: "pathem.tagListTable", in: editorView3) {
                func press3(_ id: String) {
                    find(NSButton.self, id: id, in: editorView3)?.performClick(nil)
                }
                func sheetFill(name: String, color: FileTag.Color) {
                    if let sheet = waitSheet(on: settingsWindow3), let content = sheet.contentView {
                        find(NSTextField.self, id: "pathem.tagDialog.name", in: content)?
                            .stringValue = name
                        find(NSPopUpButton.self, id: "pathem.tagDialog.color", in: content)?
                            .selectItem(withTitle: TagColors.label(color))
                        closeSheet(sheet, button: "OK")
                    }
                }
                func report3() -> String {
                    guard let sheet = waitSheet(on: settingsWindow3),
                        let content = sheet.contentView
                    else { return "" }
                    let text = labels(in: content).joined(separator: " | ")
                    render(content, to: "report-alert-\(reportCount)")
                    reportCount += 1
                    closeSheet(sheet, button: "OK")
                    return text
                }
                // Add SpotProbe to the list, then rename it (name + color) via the editor.
                press3("pathem.tagList.add")
                sheetFill(name: "SpotProbe", color: .red)
                let row = latest.tagList.labels.firstIndex { $0.name == "SpotProbe" } ?? -1
                table3.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                press3("pathem.tagList.edit")
                sheetFill(name: "SpotProbe Renamed", color: .green)
                let renameText = report3()
                check(
                    "E1-rename-rewrote-file",
                    settle(10) { oracle(c) == ["SpotProbe Renamed\n2"] },
                    "c=\(oracle(c)) | \(renameText)")
                check("E1-rename-report-counts-files", renameText.contains("1 file"), renameText)
                // Recolor
                let row2b =
                    latest.tagList.labels.firstIndex { $0.name == "SpotProbe Renamed" } ?? -1
                table3.selectRowIndexes(IndexSet(integer: row2b), byExtendingSelection: false)
                // Spotlight re-indexes the rewritten file asynchronously: let it find the new name
                // before asking for the recolor, or the lookup (correctly) finds nothing.
                let reindexed = stablyFound("SpotProbe Renamed", timeout: 120)
                check("E1-index-caught-up-after-rename", reindexed)
                press3("pathem.tagList.edit")
                sheetFill(name: "SpotProbe Renamed", color: .blue)
                _ = report3()
                check(
                    "E1-recolor-rewrote-file", settle(10) { oracle(c) == ["SpotProbe Renamed\n4"] },
                    "c=\(oracle(c))")
                // Delete
                let row3b =
                    latest.tagList.labels.firstIndex { $0.name == "SpotProbe Renamed" } ?? -1
                table3.selectRowIndexes(IndexSet(integer: row3b), byExtendingSelection: false)
                press3("pathem.tagList.remove")
                _ = report3()
                check(
                    "E1-delete-removed-from-file", settle(10) { oracle(c).isEmpty },
                    "c=\(oracle(c))")
            } else {
                check("E1-real-spotlight", false, "editor missing")
            }
        }
        finish()
    }
}

nonisolated(unsafe) private var reportCount = 0

/// A drawing of an NSMenu's items for owner review (AppKit's own menu window cannot be captured
/// in-process): dot image, title, check or mixed mark, dimmed when disabled.
@MainActor
private final class TagsMenuSnapshot: NSView {
    private let rows: [(NSImage?, String, NSControl.StateValue, Bool, Bool, Bool)]
    private let heading: String

    init(menu: NSMenu, title: String) {
        heading = title
        rows = menu.items.map {
            ($0.image, $0.title, $0.state, $0.isEnabled, $0.isSeparatorItem, $0.submenu != nil)
        }
        super.init(
            frame: NSRect(x: 0, y: 0, width: 440, height: 30 + CGFloat(menu.items.count) * 22 + 10))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        let head: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor,
        ]
        (heading + "  [contents of the real NSMenu items, drawn for review]").draw(
            at: NSPoint(x: 8, y: 6), withAttributes: head)
        var y: CGFloat = 26
        for (image, title, state, enabled, separator, submenu) in rows {
            if separator {
                NSColor.separatorColor.setFill()
                NSRect(x: 8, y: y + 10, width: bounds.width - 16, height: 1).fill()
            } else {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.menuFont(ofSize: 13),
                    .foregroundColor: enabled
                        ? NSColor.labelColor : NSColor.disabledControlTextColor,
                ]
                let mark = state == .on ? "✓" : (state == .mixed ? "–" : "")
                mark.draw(at: NSPoint(x: 8, y: y + 2), withAttributes: attrs)
                image?.draw(in: NSRect(x: 26, y: y + 4, width: 12, height: 12))
                title.draw(at: NSPoint(x: 46, y: y + 2), withAttributes: attrs)
                if submenu {
                    "›".draw(at: NSPoint(x: bounds.width - 20, y: y + 2), withAttributes: attrs)
                }
            }
            y += 22
        }
    }
}
#endif
