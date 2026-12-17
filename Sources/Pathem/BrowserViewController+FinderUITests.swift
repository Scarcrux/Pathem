#if DEBUG
import AVFoundation
import AppKit
import PathemEngine

@MainActor
extension BrowserViewController {
    /// Drive the menus installed on real views, not a detached substitute menu.
    func runFinderUIAutomation() -> Never {
        var results: [(String, Bool, String)] = []
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            results.append((name, ok, detail))
            let line = "FINDERUI: \(ok ? "PASS" : "FAIL") \(name) \(detail)\n"
            FileHandle.standardOutput.write(Data(line.utf8))
        }
        func settle(_ seconds: Double = 3, until condition: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            repeat {
                if condition() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            } while Date() < end
            return condition()
        }
        func finish() -> Never {
            let passed = results.filter { $0.1 }.count
            print(
                "RESULT: \(passed == results.count ? "PASS" : "FAIL") (\(passed)/\(results.count))")
            exit(passed == results.count ? 0 : 1)
        }
        guard let window = view.window, let pane = activePane else {
            check("finder-has-window", false)
            finish()
        }
        window.setContentSize(NSSize(width: 1200, height: 820))
        window.presentForAutomation()
        AutomationActivation.activate()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("pathem-finder-ui-\(UUID())")
        let source = root.appendingPathComponent("source.txt")
        let package = root.appendingPathComponent("Sample.app")
        let target = root.appendingPathComponent("ordinary/target.txt")
        do {
            try fm.createDirectory(
                at: package.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            try fm.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "archive payload".write(to: source, atomically: true, encoding: .utf8)
            try "original payload".write(to: target, atomically: true, encoding: .utf8)
            try "package payload".write(
                to: package.appendingPathComponent("Contents/inside.txt"), atomically: true,
                encoding: .utf8)
            try fm.createSymbolicLink(
                at: root.appendingPathComponent("target-link"), withDestinationURL: target)
        } catch {
            check("finder-fixture", false, error.localizedDescription)
            finish()
        }
        // Each fixture lives in a unique disposable directory; never touch real user files.
        defer { try? fm.removeItem(at: root) }
        func navigateRoot() {
            pane.navigate(to: root)
            check(
                "finder-root-listed",
                settle { pane.currentURL.path == root.path && pane.debugHasEntry("source.txt") },
                "path=\(pane.currentURL.path)")
        }
        func fileMenu(in view: NSView) -> NSMenu? {
            if let menu = view.menu,
                menu.items.contains(where: { ($0.representedObject as? String) == "files.open" })
            {
                return menu
            }
            for child in view.subviews {
                if let found = fileMenu(in: child) { return found }
            }
            return nil
        }
        func item(_ id: String, in menu: NSMenu) -> NSMenuItem? {
            menu.items.first { ($0.representedObject as? String) == id }
        }
        func select(_ names: [String], menu: NSMenu) {
            pane.debugSelectNames(names)
            check(
                "finder-selection-delivered", Set(pane.selectedEntries.map(\.name)) == Set(names),
                names.joined(separator: ","))
            menu.delegate?.menuNeedsUpdate?(menu)
            window.makeFirstResponder(pane.keyView)
            // Background automation cannot acquire NSApp.keyWindow on this host. Resolve
            // and validate through this real window's responder chain instead of silently
            // accepting AppKit's disabled nil-key-window fallback as a product failure.
            for item in menu.items {
                guard let action = item.action else { continue }
                var responder: NSResponder? = window.firstResponder
                while let current = responder, !current.responds(to: action) {
                    responder = current.nextResponder
                }
                item.isEnabled =
                    (responder as? NSMenuItemValidation)?.validateMenuItem(item) ?? false
            }
        }
        func visible(_ id: String, in menu: NSMenu) -> Bool {
            item(id, in: menu).map { !$0.isHidden } ?? false
        }
        func dispatch(_ id: String, menu: NSMenu) {
            guard let item = item(id, in: menu), let action = item.action else {
                check("finder-dispatch-\(id)", false, "missing menu action")
                return
            }
            let enabled = item.isEnabled && !item.isHidden
            let routed =
                enabled && (window.firstResponder?.tryToPerform(action, with: item) ?? false)
            check(
                "finder-dispatch-\(id)", enabled && routed,
                "enabled=\(enabled) routed=\(routed) key=\(window.isKeyWindow) focus=\(String(describing: window.firstResponder)) active=\(activePane === pane)"
            )
        }
        // Route the installed menu through the real confirmation and coordinated move.
        // Both ends of the home link are private to this VM test fixture.
        let home = root.appendingPathComponent("fixture-home", isDirectory: true)
        CloudFolderCombine.$fixtureHome.withValue(home) {
            do {
                let drive = CloudFolderCombine.cloudDriveRoot
                let desktop = home.appendingPathComponent("Desktop", isDirectory: true)
                let migration = drive.appendingPathComponent(
                    "Desktop - Test Mac", isDirectory: true)
                try fm.createDirectory(at: desktop, withIntermediateDirectories: true)
                try fm.createDirectory(at: migration, withIntermediateDirectories: true)
                try fm.createSymbolicLink(
                    at: drive.appendingPathComponent("Desktop"), withDestinationURL: desktop)
                let conflict = migration.appendingPathComponent("shared.txt")
                let existing = desktop.appendingPathComponent("shared.txt")
                let fresh = migration.appendingPathComponent("fresh.txt")
                try Data("incoming".utf8).write(to: conflict)
                try Data("original".utf8).write(to: existing)
                try Data("fresh".utf8).write(to: fresh)
                pane.debugClickViewSwitcher(.list)
                pane.navigate(to: drive)
                guard settle(until: { pane.debugHasEntry(migration.lastPathComponent) }),
                    let menu = fileMenu(in: pane.containerView)
                else {
                    check("combine-list", false)
                    return
                }
                let id = "files.combineCloudFolder"
                select(["Desktop"], menu: menu)
                check("combine-hidden-on-destination", !visible(id, in: menu))
                select([migration.lastPathComponent], menu: menu)
                check(
                    "combine-home-link-menu",
                    visible(id, in: menu)
                        && item(id, in: menu)?.title
                            == Self.cloudFolderCombineTitle(destination: desktop)
                )
                dispatch(id, menu: menu)
                guard settle(until: { window.attachedSheet != nil }),
                    let sheet = window.attachedSheet
                else {
                    check("combine-confirmation", false)
                    return
                }
                window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
                check(
                    "combine-completed",
                    settle(10) {
                        !self.fileOperationBusy && !fm.fileExists(atPath: fresh.path)
                    })
                check(
                    "combine-preserves-conflicts",
                    (try? Data(contentsOf: conflict)) == Data("incoming".utf8)
                        && (try? Data(contentsOf: existing)) == Data("original".utf8)
                        && (try? Data(contentsOf: desktop.appendingPathComponent("fresh.txt")))
                            == Data("fresh".utf8)
                )
            } catch {
                check("combine-fixture", false, error.localizedDescription)
            }
        }
        if let mountedPath = ProcessInfo.processInfo.environment["PATHEM_FINDER_EJECT_FIXTURE"] {
            let mounted = URL(fileURLWithPath: mountedPath).resolvingSymlinksInPath()
            let sibling = mounted.deletingLastPathComponent()
                .appendingPathComponent(mounted.lastPathComponent + "-sibling")
            let marker = mounted.appendingPathComponent("pathem-owned-eject-fixture")
            let temporary = fm.temporaryDirectory.resolvingSymlinksInPath().path
            guard mounted.path.hasPrefix(temporary + "/pathem-eject-"),
                (try? String(contentsOf: marker, encoding: .utf8)) == "Pathem eject fixture",
                SidebarController.ejectableVolume(rootedAt: mounted)?.path == mounted.path,
                fm.fileExists(atPath: sibling.path),
                let other = (pane === leftTabs.activePane ? rightTabs : leftTabs).activePane
            else {
                check("finder-eject-owned-volume", false, "unsafe or unavailable fixture")
                finish()
            }

            pane.debugClickViewSwitcher(.list)
            pane.navigate(to: root)
            guard
                settle(until: {
                    pane.currentURL.path == root.path && pane.debugHasEntry("source.txt")
                }),
                let menu = fileMenu(in: pane.containerView)
            else {
                check("finder-eject-list-mounted", false)
                finish()
            }
            select([], menu: menu)
            check("finder-eject-hidden-on-boot-volume", !visible("files.ejectVolume", in: menu))
            other.navigate(to: sibling)
            pane.navigate(to: mounted)
            check(
                "finder-eject-both-panes-listed",
                settle {
                    pane.currentURL.path == mounted.path
                        && pane.debugHasEntry("pathem-owned-eject-fixture")
                        && other.currentURL.path == sibling.path
                        && other.debugHasEntry("sibling-marker")
                })
            setActiveSide(pane === leftTabs.activePane ? leftTabs : rightTabs, pane: pane)
            select([], menu: menu)
            check(
                "finder-eject-visible-in-owned-volume",
                visible("files.ejectVolume", in: menu) && volumeToEject()?.path == mounted.path)
            guard volumeToEject()?.path == mounted.path else { finish() }
            dispatch("files.ejectVolume", menu: menu)
            let unmounted = settle(8) { !fm.fileExists(atPath: marker.path) }
            func labelText(in view: NSView) -> [String] {
                let text = (view as? NSTextField).map { [$0.stringValue] } ?? []
                return text + view.subviews.flatMap(labelText(in:))
            }
            let error =
                window.attachedSheet?.contentView.map {
                    labelText(in: $0).joined(separator: " | ")
                } ?? ""
            check("finder-eject-owned-volume-unmounted", unmounted, error)
            check(
                "finder-eject-sibling-pane-stays-put",
                other.currentURL.path == sibling.path && other.debugHasEntry("sibling-marker"))
            try? fm.removeItem(at: root)
            finish()
        }

        let additions = [
            "files.compress", "files.compress7z", "files.makeAlias", "view.quickLook",
            "files.showOriginal", "files.showPackageContents",
        ]
        let applicationFileMenu = NSApp.mainMenu?.items.compactMap(\.submenu).first {
            $0.items.contains { ($0.representedObject as? String) == "files.open" }
        }
        check(
            "finder-package-file-menu-discoverable",
            applicationFileMenu?.items.contains {
                ($0.representedObject as? String) == "files.showPackageContents"
            } == true)
        navigateRoot()
        check(
            "finder-services-menu-installed",
            NSApp.servicesMenu != nil
                && NSApp.mainMenu?.items.first?.submenu?.items.contains {
                    $0.submenu === NSApp.servicesMenu
                } == true)
        for mode in ViewFormat.ViewMode.allCases {
            pane.debugClickViewSwitcher(mode)
            check(
                "finder-view-\(mode.rawValue)",
                settle { pane.viewMode == mode && pane.debugHasEntry("source.txt") })
            guard let menu = fileMenu(in: pane.containerView) else {
                check("finder-menu-\(mode.rawValue)", false)
                continue
            }
            check(
                "finder-entries-\(mode.rawValue)",
                additions.allSatisfy {
                    item($0, in: menu)?.image != nil && !(item($0, in: menu)?.title.isEmpty ?? true)
                })
            if mode == .gallery {
                func collections(in view: NSView) -> [NSCollectionView] {
                    (view as? NSCollectionView).map { [$0] }
                        ?? view.subviews.flatMap { collections(in: $0) }
                }
                guard let collection = collections(in: pane.containerView).first,
                    let layout = collection.collectionViewLayout as? NSCollectionViewFlowLayout,
                    let scroller = collection.enclosingScrollView
                else {
                    check("finder-gallery-instrument", false)
                    continue
                }
                for size in [
                    NSSize(width: 720, height: 420), NSSize(width: 1200, height: 820),
                    NSSize(width: 1600, height: 1000),
                ] {
                    window.setContentSize(size)
                    view.layoutSubtreeIfNeeded()
                    for style in [NSScroller.Style.legacy, .overlay] {
                        scroller.scrollerStyle = style
                        scroller.tile()
                        let needed =
                            layout.itemSize.height + layout.sectionInset.top
                            + layout.sectionInset.bottom
                        let available = scroller.contentSize.height
                        check(
                            "finder-gallery-filmstrip-\(Int(size.width))-\(style.rawValue)",
                            available > needed,
                            "clip=\(available) item+insets=\(needed) outer=\(scroller.frame.height)"
                        )
                    }
                    scroller.scrollerStyle = .legacy
                }
                window.setContentSize(NSSize(width: 1200, height: 820))
                view.layoutSubtreeIfNeeded()
            }
            select(["source.txt"], menu: menu)
            check(
                "finder-shortcut-selection-\(mode.rawValue)",
                visible("tools.runShortcut", in: menu)
                    && item("tools.runShortcut", in: menu)?.isEnabled == ShortcutsRunner.isAvailable
            )
            // An ordinary local file is not an iCloud item: neither cloud entry is offered. (Real
            // iCloud items are environmental and not created here.)
            check(
                "finder-cloud-entries-absent-for-local-file-\(mode.rawValue)",
                !visible("files.download", in: menu) && !visible("files.offload", in: menu),
                "download=\(visible("files.download", in: menu)) offload=\(visible("files.offload", in: menu))"
            )
            // Services: the view that owns the selection must answer the requestor query for the
            // two file types, write the selected URLs, and decline with no selection or when a
            // return type is wanted. (Whether AppKit then draws the Services item is not visible
            // in-process.)
            do {
                let responder = pane.keyView
                let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
                func answers(
                    _ send: NSPasteboard.PasteboardType?, _ ret: NSPasteboard.PasteboardType?
                )
                    -> Bool
                {
                    (responder.validRequestor(forSendType: send, returnType: ret) as AnyObject?)
                        === responder
                }
                check(
                    "finder-services-appkit-writer-selector-\(mode.rawValue)",
                    pane.keyView.responds(
                        to: NSSelectorFromString("writeSelectionToPasteboard:types:")))
                check(
                    "finder-services-requestor-with-selection-\(mode.rawValue)",
                    answers(.fileURL, nil) && answers(filenames, nil),
                    "fileURL=\(answers(.fileURL, nil)) filenames=\(answers(filenames, nil))")
                check(
                    "finder-services-declines-return-and-text-\(mode.rawValue)",
                    !answers(.fileURL, .string) && !answers(.string, nil))
                // A service asks for one type at a time; check each on its own pasteboard.
                func written(_ types: [NSPasteboard.PasteboardType]) -> (Bool, [String], [String]) {
                    let board = NSPasteboard(name: NSPasteboard.Name("pathem-services-\(UUID())"))
                    defer { board.releaseGlobally() }
                    let ok =
                        (responder as? FileServicesWriter)?.writeSelection(to: board, types: types)
                        ?? false
                    let urls = (board.pasteboardItems ?? []).compactMap {
                        $0.string(forType: .fileURL).flatMap(URL.init(string:))?.lastPathComponent
                    }
                    let names = (board.propertyList(forType: filenames) as? [String] ?? [])
                        .map { ($0 as NSString).lastPathComponent }
                    return (ok, urls, names)
                }
                let asURL = written([.fileURL])
                let asNames = written([filenames])
                check(
                    "finder-services-writes-selected-urls-\(mode.rawValue)",
                    asURL.0 && asURL.1 == ["source.txt"] && asNames.0
                        && asNames.2 == ["source.txt"],
                    "fileURL=\(asURL) filenames=\(asNames)")
                // A folder plus a file must survive each Services representation.
                select(["source.txt", "ordinary"], menu: menu)
                let expected: Set<String> = ["source.txt", "ordinary"]
                let modern = written([.fileURL])
                let legacy = written([filenames])
                check(
                    "finder-services-multiple-urls-\(mode.rawValue)",
                    modern.0 && modern.1.count == 2 && Set(modern.1) == expected)
                check(
                    "finder-services-multiple-paths-\(mode.rawValue)",
                    legacy.0 && legacy.2.count == 2 && Set(legacy.2) == expected)
                select(["source.txt"], menu: menu)
                pane.setHiddenContextItems(["@services"])
                let hiddenAnswer = answers(.fileURL, nil)
                pane.setHiddenContextItems([])
                check(
                    "finder-services-hidden-entry-declines-\(mode.rawValue)",
                    !hiddenAnswer && answers(.fileURL, nil))
                pane.debugSelectNames([])
                check(
                    "finder-services-declines-without-selection-\(mode.rawValue)",
                    !answers(.fileURL, nil) && !answers(filenames, nil))
                pane.debugSelectNames(["source.txt"])
            }
            let tagsMenu = menu.items.compactMap(\.submenu).first {
                $0.items.contains { ($0.representedObject as? String) == "tags.clear" }
            }
            check(
                "finder-named-labels-context-\(mode.rawValue)",
                tagsMenu?.items.compactMap { $0.representedObject as? FileLabel }.count
                    == LabelSet.default.labels.count)
            if let tagsMenu, let label = LabelSet.default.labels.first {
                func currentLabelItem() -> NSMenuItem? {
                    tagsMenu.delegate?.menuNeedsUpdate?(tagsMenu)
                    return tagsMenu.items.first { ($0.representedObject as? FileLabel) == label }
                }
                let second = root.appendingPathComponent("ordinary")
                do {
                    try FileTags.setTags([label.tag], on: source)
                    try FileTags.setTags([], on: second)
                    select(["source.txt", "ordinary"], menu: menu)
                    check(
                        "finder-pane-actions-tag-mixed-\(mode.rawValue)",
                        pane.makeTagsSubmenu().items.first {
                            ($0.representedObject as? Int) == label.tag.color.rawValue
                        }?.state == .mixed)
                    guard let labelItem = currentLabelItem(), let action = labelItem.action else {
                        check("finder-label-current-item-\(mode.rawValue)", false)
                        continue
                    }
                    check(
                        "finder-label-mixed-\(mode.rawValue)",
                        labelItem.state == .mixed && validateMenuItem(labelItem))
                    check(
                        "finder-label-dispatch-\(mode.rawValue)",
                        window.firstResponder?.tryToPerform(action, with: labelItem) == true)
                    check(
                        "finder-label-written-both-\(mode.rawValue)",
                        [source, second].allSatisfy { FileTags.tags(of: $0).contains(label.tag) })
                    check(
                        "finder-label-refresh-keeps-selection-\(mode.rawValue)",
                        Set(pane.selectedEntries.map(\.name)) == ["source.txt", "ordinary"])
                    let appliedState = currentLabelItem()?.state
                    check(
                        "finder-label-all-checkmarked-\(mode.rawValue)", appliedState == .on,
                        "state=\(appliedState?.rawValue ?? -1) selection=\(pane.selectedEntries.map(\.name)) folder=\(pane.currentURL.lastPathComponent)"
                    )
                    select(["source.txt", "ordinary"], menu: menu)
                    let removed =
                        currentLabelItem().map {
                            window.firstResponder?.tryToPerform(action, with: $0) == true
                        } ?? false
                    check(
                        "finder-label-toggle-removes-both-\(mode.rawValue)",
                        removed && currentLabelItem()?.state == .off
                            && [source, second].allSatisfy { FileTags.tags(of: $0).isEmpty })
                    select([], menu: menu)
                    check(
                        "finder-label-empty-disabled-\(mode.rawValue)",
                        currentLabelItem().map { !validateMenuItem($0) } == true
                    )
                } catch {
                    check(
                        "finder-label-fixture-\(mode.rawValue)", false, error.localizedDescription)
                }
                select(["source.txt"], menu: menu)
            }
            check(
                "finder-file-controls-\(mode.rawValue)",
                ["files.compress", "files.compress7z", "files.makeAlias", "view.quickLook"]
                    .allSatisfy { visible($0, in: menu) && item($0, in: menu)?.isEnabled == true }
                    && !visible("files.showOriginal", in: menu)
                    && !visible("files.showPackageContents", in: menu))
            check(
                "finder-invalid-original-refused-\(mode.rawValue)",
                !commands.perform("files.showOriginal")
                    && !commands.perform("files.showPackageContents"))
            select(["Sample.app"], menu: menu)
            check(
                "finder-package-positive-\(mode.rawValue)",
                visible("files.showPackageContents", in: menu)
                    && item("files.showPackageContents", in: menu)?.isEnabled == true)
            select(["ordinary"], menu: menu)
            check(
                "finder-directory-negative-\(mode.rawValue)",
                !visible("files.showPackageContents", in: menu))
            select(["Sample.app", "source.txt"], menu: menu)
            check(
                "finder-mixed-negative-\(mode.rawValue)",
                !visible("files.showPackageContents", in: menu)
                    && !visible("files.showOriginal", in: menu))
            select(["target-link", "Sample.app"], menu: menu)
            check(
                "finder-package-and-link-commands-disabled-\(mode.rawValue)",
                !visible("files.showOriginal", in: menu)
                    && !visible("files.showPackageContents", in: menu)
                    && commands.command("files.showOriginal")?.isEnabled() == false
                    && commands.command("files.showPackageContents")?.isEnabled() == false)
            select(["target-link"], menu: menu)
            check(
                "finder-link-positive-\(mode.rawValue)",
                visible("files.showOriginal", in: menu)
                    && item("files.showOriginal", in: menu)?.isEnabled == true)
            select([], menu: menu)
            check(
                "finder-empty-negative-\(mode.rawValue)",
                additions.allSatisfy { !visible($0, in: menu) })
            check(
                "finder-empty-commands-refused-\(mode.rawValue)",
                additions.allSatisfy { !commands.perform($0) })
            let rows = menu.items.filter { !$0.isHidden }
            check(
                "finder-separators-\(mode.rawValue)",
                rows.first?.isSeparatorItem != true && rows.last?.isSeparatorItem != true
                    && !zip(rows, rows.dropFirst()).contains {
                        $0.isSeparatorItem && $1.isSeparatorItem
                    })
        }
        pane.debugClickViewSwitcher(.list)
        check(
            "finder-action-list-ready",
            settle { pane.viewMode == .list && pane.debugHasEntry("source.txt") })
        guard let menu = fileMenu(in: pane.containerView) else {
            check("finder-action-menu", false)
            finish()
        }
        if ProcessInfo.processInfo.environment["PATHEM_FINDER_ACTIVITY_SAMPLE"] == "1" {
            guard let log = OperationLogger.shared.log else {
                check("finder-duplicate-activity-log", false, "missing scratch activity log")
                finish()
            }
            func confirmDelete(_ choice: Int, start: () -> Void) -> Bool {
                start()
                guard settle(until: { cursorConfirm.debugPopover?.isShown == true }),
                    let content = cursorConfirm.debugPopover?.contentViewController?.view
                else { return false }
                func button(in view: NSView) -> NSButton? {
                    if let button = view as? NSButton, button.tag == choice { return button }
                    return view.subviews.lazy.compactMap { button(in: $0) }.first
                }
                guard let decision = button(in: content) else { return false }
                decision.performClick(nil)
                return settle { !fileConfirmationPending }
            }
            if ProcessInfo.processInfo.environment["PATHEM_EMPTY_TRASH_ACTIVITY_SAMPLE"] == "1" {
                let scratchTrash = root.resolvingSymlinksInPath()
                    .appendingPathComponent("activity-trash", isDirectory: true)
                let trashed = ["first.txt", "second.txt"].map {
                    scratchTrash.appendingPathComponent($0)
                }
                do {
                    try fm.createDirectory(at: scratchTrash, withIntermediateDirectories: false)
                    for item in trashed { try Data(item.lastPathComponent.utf8).write(to: item) }
                } catch {
                    check("finder-empty-trash-activity-fixture", false, error.localizedDescription)
                    finish()
                }
                guard
                    let listed = try? fm.contentsOfDirectory(
                        at: scratchTrash, includingPropertiesForKeys: nil),
                    Set(listed.map(\.lastPathComponent)) == Set(trashed.map(\.lastPathComponent))
                else {
                    check("finder-empty-trash-activity-listing", false)
                    finish()
                }
                let expectedPaths = Set(listed.map(\.path))
                check(
                    "finder-empty-trash-activity-cancel",
                    confirmDelete(1) { emptyTrashDirectory(scratchTrash) }
                        && trashed.allSatisfy { fm.fileExists(atPath: $0.path) }
                        && !log.entries(limit: 20).contains { $0.operation == "emptyTrash" })
                check(
                    "finder-empty-trash-activity-confirm",
                    confirmDelete(0) {
                        emptyTrashDirectory(scratchTrash)
                    })
                check(
                    "finder-empty-trash-activity-receipt",
                    settle {
                        trashed.allSatisfy { !fm.fileExists(atPath: $0.path) }
                            && fm.fileExists(atPath: source.path)
                            && log.entries(limit: 20).contains {
                                $0.operation == "emptyTrash"
                                    && Set($0.sources) == expectedPaths
                                    && $0.outcome == .ok && $0.undoToken == nil
                            }
                    })
                finish()
            }
            select(["source.txt"], menu: menu)
            let previousUndo = actionHistory.undoStack.last?.id
            dispatch("files.duplicate", menu: menu)
            let undo = actionHistory.undoStack.last?.id
            check("finder-duplicate-activity-undo", undo != nil && undo != previousUndo)
            check(
                "finder-duplicate-activity-receipt",
                settle {
                    log.entries(limit: 20).contains {
                        $0.operation == "duplicate" && $0.sources == [source.path]
                            && $0.destination == pane.currentURL.path && $0.outcome == .ok
                            && $0.undoToken == undo?.uuidString
                    }
                })
            select(["source.txt"], menu: menu)
            let tag = "Pathem Activity Fixture"
            check(
                "finder-set-attributes-activity-apply",
                commands.perform("files.setAttributes") && bulkAttributes.debugApplyTag(tag))
            check(
                "finder-set-attributes-activity-receipt",
                settle {
                    FileTags.tags(of: source).contains { $0.name == tag }
                        && log.entries(limit: 20).contains {
                            $0.operation == "setAttributes" && $0.sources == [source.path]
                                && $0.outcome == .ok
                        }
                })
            select(["source.txt"], menu: menu)
            check(
                "finder-split-activity-command",
                commands.perform("files.split") && settle { window.attachedSheet != nil })
            guard let splitSheet = window.attachedSheet,
                let sizeField = splitSheet.initialFirstResponder as? NSTextField
            else {
                check("finder-split-activity-sheet", false)
                finish()
            }
            sizeField.stringValue = "0.000005"
            window.endSheet(splitSheet, returnCode: .alertFirstButtonReturn)
            let parts = (1...3).map {
                root.appendingPathComponent(String(format: "source.txt.%03d", $0))
            }
            check(
                "finder-split-activity-receipt",
                settle {
                    parts.allSatisfy { fm.fileExists(atPath: $0.path) }
                        && log.entries(limit: 20).contains {
                            $0.operation == "split" && $0.sources == [source.path]
                                && $0.destination == root.path && $0.outcome == .ok
                        }
                })
            pane.reloadIfShowingListing()
            guard settle(8, until: { pane.debugHasEntry(parts[0].lastPathComponent) }) else {
                check("finder-merge-activity-listing", false)
                finish()
            }
            select([parts[0].lastPathComponent], menu: menu)
            check("finder-merge-activity-command", commands.perform("files.merge"))
            check(
                "finder-merge-activity-receipt",
                settle {
                    log.entries(limit: 20).contains {
                        guard $0.operation == "merge", $0.sources == [parts[0].path],
                            $0.outcome == .ok, let destination = $0.destination
                        else { return false }
                        return (try? Data(contentsOf: URL(fileURLWithPath: destination)))
                            == Data("archive payload".utf8)
                    }
                })
            select(["source.txt"], menu: menu)
            guard let entry = pane.selectedEntries.first, entry.name == source.lastPathComponent
            else {
                check("finder-rename-activity-selection", false)
                finish()
            }
            let renamed = root.appendingPathComponent("renamed-activity-source.txt")
            commitLocalRename(entry, to: renamed.lastPathComponent, pane: pane)
            guard settle(until: { fm.fileExists(atPath: renamed.path) }) else {
                check("finder-rename-activity-forward", false)
                finish()
            }
            actionHistory.undo()
            check(
                "finder-rename-undo-activity-receipt",
                settle {
                    fm.fileExists(atPath: source.path) && !fm.fileExists(atPath: renamed.path)
                        && log.entries(limit: 20).contains {
                            $0.operation == "undo" && $0.sources == [renamed.path]
                                && $0.destination == source.path && $0.outcome == .ok
                        }
                })
            actionHistory.redo()
            check(
                "finder-rename-redo-activity-receipt",
                settle {
                    fm.fileExists(atPath: renamed.path) && !fm.fileExists(atPath: source.path)
                        && log.entries(limit: 20).contains {
                            $0.operation == "redo" && $0.sources == [source.path]
                                && $0.destination == renamed.path && $0.outcome == .ok
                        }
                })
            actionHistory.undo()
            check("finder-rename-activity-restored", settle { pane.debugHasEntry("source.txt") })
            select(["source.txt"], menu: menu)
            check(
                "finder-encrypted-image-activity-command",
                commands.perform("files.encryptDMG") && settle { window.attachedSheet != nil })
            func secureField(in view: NSView) -> NSSecureTextField? {
                if let field = view as? NSSecureTextField { return field }
                return view.subviews.lazy.compactMap { secureField(in: $0) }.first
            }
            guard let imageSheet = window.attachedSheet,
                let passwordField = imageSheet.contentView.flatMap({ secureField(in: $0) })
            else {
                check("finder-encrypted-image-activity-sheet", false)
                finish()
            }
            let fixturePassword = UUID().uuidString
            passwordField.stringValue = fixturePassword
            window.endSheet(imageSheet, returnCode: .alertFirstButtonReturn)
            let image = root.appendingPathComponent("source.dmg")
            check(
                "finder-encrypted-image-activity-output",
                settle(20) {
                    log.entries(limit: 20).contains {
                        $0.operation == "encryptDMG" && $0.sources == [source.path]
                            && $0.destination == image.path && $0.outcome == .ok
                    } && ((try? image.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
                })
            select(["source.txt"], menu: menu)
            guard commands.perform("files.encryptDMG"),
                settle(until: { window.attachedSheet != nil }),
                let failureSheet = window.attachedSheet,
                let failurePasswordField = failureSheet.contentView.flatMap({ secureField(in: $0) })
            else {
                check("finder-encrypted-image-failure-sheet", false)
                finish()
            }
            let movedSource = root.appendingPathComponent("temporarily-moved-source.txt")
            do {
                try fm.moveItem(at: source, to: movedSource)
            } catch {
                check("finder-encrypted-image-failure-fixture", false, error.localizedDescription)
                finish()
            }
            failurePasswordField.stringValue = fixturePassword
            window.endSheet(failureSheet, returnCode: .alertFirstButtonReturn)
            check(
                "finder-encrypted-image-activity-failure",
                settle(20) {
                    window.attachedSheet != nil
                        && log.entries(limit: 20).contains {
                            $0.operation == "encryptDMG" && $0.sources == [source.path]
                                && $0.destination == nil && $0.outcome == .failed
                                && $0.error == L("dmg.failed", "Couldn’t create the disk image")
                        }
                })
            if let failureAlert = window.attachedSheet {
                window.endSheet(failureAlert, returnCode: .alertFirstButtonReturn)
            }
            do {
                try fm.moveItem(at: movedSource, to: source)
            } catch {
                check("finder-encrypted-image-failure-restore", false, error.localizedDescription)
                finish()
            }
            let entries = log.entries(limit: 20).filter { $0.operation == "encryptDMG" }
            let encodedEntries = try? JSONEncoder().encode(entries)
            check(
                "finder-encrypted-image-activity-no-password",
                !entries.isEmpty
                    && encodedEntries.map {
                        !String(decoding: $0, as: UTF8.self).contains(fixturePassword)
                    }
                        == true
            )
            let backup = root.appendingPathComponent("activity-backup", isDirectory: true)
            Task { await self.performBackup([source], to: backup) }
            check(
                "finder-backup-activity-receipt",
                settle(20) {
                    log.entries(limit: 20).contains {
                        $0.operation == "backup" && $0.sources == [source.path]
                            && $0.destination == backup.path && $0.outcome == .ok
                    }
                        && (try? Data(
                            contentsOf: backup.appendingPathComponent(source.lastPathComponent)))
                            == Data("archive payload".utf8)
                        && (try? Data(contentsOf: source)) == Data("archive payload".utf8)
                })
            if let backupAlert = window.attachedSheet {
                window.endSheet(backupAlert, returnCode: .alertFirstButtonReturn)
            }
            // Seed only our scratch entry. The real Trash is never read or written.
            pane.reloadIfShowingListing()
            guard settle(8, until: { pane.debugHasEntry(source.lastPathComponent) }) else {
                check("finder-put-back-activity-listing", false)
                finish()
            }
            let restored = root.appendingPathComponent("ordinary/restored.txt")
            select(["source.txt"], menu: menu)
            guard pane.selectedLocalURLs().map(\.path) == [source.path] else {
                check("finder-put-back-activity-selection", false)
                finish()
            }
            trashOrigins[source.path] = restored.path
            putBackSelection()
            check(
                "finder-put-back-activity-restore",
                !fm.fileExists(atPath: source.path) && trashOrigins[source.path] == nil
                    && (try? Data(contentsOf: restored)) == Data("archive payload".utf8))
            check(
                "finder-put-back-activity-receipt",
                settle {
                    log.entries(limit: 20).contains {
                        $0.operation == "putBack" && $0.sources == [source.path]
                            && $0.outcome == .ok && $0.undoToken == nil
                    }
                })
            let disposablePart = parts[2]
            select([disposablePart.lastPathComponent], menu: menu)
            guard pane.selectedLocalURLs().map(\.path) == [disposablePart.path],
                fm.fileExists(atPath: disposablePart.path)
            else {
                check("finder-delete-immediately-activity-fixture", false)
                finish()
            }
            check(
                "finder-delete-immediately-activity-cancel",
                confirmDelete(1, start: deleteImmediatelySelection)
                    && fm.fileExists(atPath: disposablePart.path)
                    && !log.entries(limit: 20).contains { $0.operation == "deleteImmediately" })
            check(
                "finder-delete-immediately-activity-confirm",
                confirmDelete(0, start: deleteImmediatelySelection))
            check(
                "finder-delete-immediately-activity-receipt",
                settle {
                    !fm.fileExists(atPath: disposablePart.path)
                        && log.entries(limit: 20).contains {
                            $0.operation == "deleteImmediately"
                                && $0.sources == [disposablePart.path]
                                && $0.outcome == .ok && $0.undoToken == nil
                        }
                })
            let shelfPart = parts[1]
            guard let shelfBytes = try? Data(contentsOf: shelfPart), !shelfBytes.isEmpty else {
                check("finder-shelf-trash-activity-fixture", false)
                finish()
            }
            shelf.add([shelfPart])
            let priorShelfUndo = actionHistory.undoStack.last?.id
            shelfTrash([shelfPart])
            guard let shelfUndo = actionHistory.undoStack.last?.id, shelfUndo != priorShelfUndo
            else {
                check("finder-shelf-trash-activity-undo", false)
                finish()
            }
            check(
                "finder-shelf-trash-activity-receipt",
                settle {
                    !fm.fileExists(atPath: shelfPart.path)
                        && log.entries(limit: 20).contains {
                            $0.operation == "trash" && $0.sources == [shelfPart.path]
                                && $0.outcome == .ok && $0.undoToken == shelfUndo.uuidString
                        }
                })
            actionHistory.undo()
            check(
                "finder-shelf-trash-activity-restored",
                settle { (try? Data(contentsOf: shelfPart)) == shelfBytes })
            let cleanupHome = root.appendingPathComponent("activity-cleanup-home")
            let support = cleanupHome.appendingPathComponent("Library/Caches/Sample")
                .standardizedFileURL
            let supportFile = support.appendingPathComponent("marker.txt")
            let packageFile = package.appendingPathComponent("Contents/inside.txt")
            do {
                try fm.createDirectory(at: support, withIntermediateDirectories: true)
                try Data("support payload".utf8).write(to: supportFile)
            } catch {
                check("finder-app-cleanup-activity-fixture", false, error.localizedDescription)
                finish()
            }
            let priorCleanupUndo = actionHistory.undoStack.last?.id
            confirmAppCleanup(package, home: cleanupHome, over: window)
            guard settle(until: { window.attachedSheet != nil }),
                let cleanupSheet = window.attachedSheet
            else {
                check("finder-app-cleanup-activity-sheet", false)
                finish()
            }
            window.endSheet(cleanupSheet, returnCode: .alertFirstButtonReturn)
            check(
                "finder-app-cleanup-activity-receipt",
                settle {
                    guard let undo = actionHistory.undoStack.last?.id, undo != priorCleanupUndo
                    else { return false }
                    return !fm.fileExists(atPath: package.path)
                        && !fm.fileExists(atPath: support.path)
                        && log.entries(limit: 20).contains {
                            $0.operation == "trash"
                                && Set($0.sources) == Set([package.path, support.path])
                                && $0.outcome == .ok && $0.undoToken == undo.uuidString
                        }
                })
            if actionHistory.undoStack.last?.id != priorCleanupUndo { actionHistory.undo() }
            check(
                "finder-app-cleanup-activity-restored",
                settle {
                    (try? Data(contentsOf: packageFile)) == Data("package payload".utf8)
                        && (try? Data(contentsOf: supportFile)) == Data("support payload".utf8)
                })
            let audio = root.appendingPathComponent("activity-audio.m4a")
            do {
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100,
                    AVNumberOfChannelsKey: 1,
                ]
                let writer = try AVAudioFile(forWriting: audio, settings: settings)
                guard
                    let samples = AVAudioPCMBuffer(
                        pcmFormat: writer.processingFormat, frameCapacity: 4410),
                    let channel = samples.floatChannelData?[0]
                else {
                    check("finder-media-activity-fixture", false, "could not allocate PCM samples")
                    finish()
                }
                samples.frameLength = samples.frameCapacity
                channel.initialize(repeating: 0, count: Int(samples.frameLength))
                try writer.write(from: samples)
            } catch {
                check("finder-media-activity-fixture", false, error.localizedDescription)
                finish()
            }
            pane.reloadIfShowingListing()
            guard settle(8, until: { pane.debugHasEntry(audio.lastPathComponent) }) else {
                check("finder-media-activity-listing", false)
                finish()
            }
            select([audio.lastPathComponent], menu: menu)
            let priorMediaUndo = actionHistory.undoStack.last?.id
            check("finder-media-activity-command", commands.perform("media.extractAudio"))
            check(
                "finder-media-activity-receipt",
                settle(20) {
                    guard let undo = actionHistory.undoStack.last?.id, undo != priorMediaUndo else {
                        return false
                    }
                    return log.entries(limit: 20).contains {
                        $0.operation == "convertMedia" && $0.sources == [audio.path]
                            && $0.destination == root.path && $0.outcome == .ok
                            && $0.undoToken == undo.uuidString
                    }
                })
            let outputs =
                (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey]))?
                .filter {
                    $0.pathExtension == "m4a" && $0.lastPathComponent != audio.lastPathComponent
                } ?? []
            check(
                "finder-media-activity-output",
                outputs.count == 1
                    && outputs.allSatisfy {
                        ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
                    } && fm.fileExists(atPath: audio.path))
            if let videoFixture = ProcessInfo.processInfo.environment[
                "PATHEM_ACTIVITY_VIDEO_FIXTURE"],
                !videoFixture.isEmpty
            {
                let video = root.appendingPathComponent("activity-video.mp4")
                do {
                    try fm.copyItem(at: URL(fileURLWithPath: videoFixture), to: video)
                } catch {
                    check("finder-mp4-activity-fixture", false, error.localizedDescription)
                    finish()
                }
                pane.reloadIfShowingListing()
                guard settle(8, until: { pane.debugHasEntry(video.lastPathComponent) }) else {
                    check("finder-mp4-activity-listing", false)
                    finish()
                }
                select([video.lastPathComponent], menu: menu)
                let priorVideoUndo = actionHistory.undoStack.last?.id
                check("finder-mp4-activity-command", commands.perform("media.convertToMP4"))
                check(
                    "finder-mp4-activity-receipt",
                    settle(30) {
                        guard let undo = actionHistory.undoStack.last?.id, undo != priorVideoUndo
                        else { return false }
                        return log.entries(limit: 20).contains {
                            $0.operation == "convertMedia" && $0.sources == [video.path]
                                && $0.destination == root.path && $0.outcome == .ok
                                && $0.undoToken == undo.uuidString
                        }
                    })
                let outputs =
                    (try? fm.contentsOfDirectory(
                        at: root, includingPropertiesForKeys: [.fileSizeKey]))?
                    .filter {
                        $0.pathExtension == "mp4" && $0.lastPathComponent != video.lastPathComponent
                    } ?? []
                check(
                    "finder-mp4-activity-output",
                    outputs.count == 1
                        && outputs.allSatisfy {
                            ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
                        } && fm.contentsEqual(atPath: video.path, andPath: videoFixture))
            }
            finish()
        }
        select(["Sample.app"], menu: menu)
        dispatch("files.showPackageContents", menu: menu)
        check(
            "finder-package-browsed-not-launched",
            settle { pane.currentURL.path == package.path && pane.debugHasEntry("Contents") })
        navigateRoot()
        select(["target-link"], menu: menu)
        dispatch("files.showOriginal", menu: menu)
        check(
            "finder-original-revealed-visible",
            settle {
                pane.currentURL.path == target.deletingLastPathComponent().path
                    && pane.selectedEntries.first?.name == "target.txt"
                    && pane.debugRowVisible("target.txt")
            })
        navigateRoot()
        select(["source.txt"], menu: menu)
        dispatch("files.makeAlias", menu: menu)
        let alias = root.appendingPathComponent("source alias.txt")
        check(
            "finder-alias-created-resolves",
            settle { fm.fileExists(atPath: alias.path) }
                && Self.resolveOriginal(of: alias)?.standardizedFileURL
                    == source.standardizedFileURL
        )
        check(
            "finder-alias-selected-visible",
            settle {
                pane.selectedEntries.first?.name == alias.lastPathComponent
                    && pane.debugRowVisible(alias.lastPathComponent)
            }, "selected=\(pane.selectedEntries.map(\.name))")
        select([alias.lastPathComponent], menu: menu)
        check(
            "finder-alias-original-offered",
            visible("files.showOriginal", in: menu)
                && item("files.showOriginal", in: menu)?.isEnabled == true)
        dispatch("files.showOriginal", menu: menu)
        check(
            "finder-alias-original-selected-visible",
            settle {
                pane.selectedEntries.first?.name == source.lastPathComponent
                    && pane.debugRowVisible(source.lastPathComponent)
            })
        for (id, ext) in [("files.compress", "zip"), ("files.compress7z", "7z")] {
            select(["source.txt"], menu: menu)
            dispatch(id, menu: menu)
            let archive = root.appendingPathComponent("source.\(ext)")
            check(
                "finder-\(ext)-created",
                settle(8) {
                    fm.fileExists(atPath: archive.path)
                        && pane.debugHasEntry(archive.lastPathComponent)
                })
            check(
                "finder-\(ext)-selected-visible",
                settle {
                    pane.selectedEntries.first?.name == archive.lastPathComponent
                        && pane.debugRowVisible(archive.lastPathComponent)
                }, "selected=\(pane.selectedEntries.map(\.name))")
            var finished = false
            var restored = false
            let output = root.appendingPathComponent("extracted-\(ext)")
            Task { @MainActor in
                do {
                    try await Archiver.extract(archive, to: output)
                    restored =
                        (try? String(
                            contentsOf: output.appendingPathComponent("source.txt"), encoding: .utf8
                        )) == "archive payload"
                } catch { print("FINDERUI: extraction error \(error)") }
                finished = true
            }
            check("finder-\(ext)-round-trip", settle(8) { finished } && restored)
        }
        check(
            "finder-source-preserved",
            (try? String(contentsOf: source, encoding: .utf8)) == "archive payload")
        // Deliver the action first, then change context before the async compressor can finish.
        if let other = (pane === leftTabs.activePane ? rightTabs : leftTabs).activePane {
            let otherFolder = target.deletingLastPathComponent()
            other.navigate(to: otherFolder)
            check("finder-race-other-listed", settle { other.debugHasEntry("target.txt") })
            other.debugSelectNames(["target.txt"])
            select(["source.txt"], menu: menu)
            let before = Set((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            dispatch("files.compress", menu: menu)
            other.debugClickViewSwitcher(.list)
            let name = "source 2.zip"
            check(
                "finder-race-origin-archive-selected",
                settle(8) { pane.debugHasEntry(name) && pane.selectedEntries.first?.name == name },
                "existing=\(before.contains(name)) selected=\(pane.selectedEntries.map(\.name))")
            check(
                "finder-race-other-unchanged",
                activePane === other && other.currentURL.path == otherFolder.path
                    && other.selectedEntries.first?.name == "target.txt")
            pane.debugClickViewSwitcher(.list)
            select(["source.txt"], menu: menu)
            dispatch("files.compress7z", menu: menu)
            pane.navigate(to: otherFolder)
            check("finder-race-navigation-listed", settle { pane.debugHasEntry("target.txt") })
            pane.debugSelectNames(["target.txt"])
            check(
                "finder-race-navigation-archive-finished",
                settle(8) { fm.fileExists(atPath: root.appendingPathComponent("source 2.7z").path) }
            )
            _ = settle(0.4) { false }
            check(
                "finder-race-navigation-unchanged",
                pane.currentURL.path == otherFolder.path
                    && pane.selectedEntries.first?.name == "target.txt")
        } else {
            check("finder-race-other-pane", false)
        }
        navigateRoot()
        pane.showSmartResults(
            [FileEntry(name: "source.txt", isDirectory: false, size: 1, modificationDate: nil)],
            title: "Fixture smart results")
        pane.debugSelectNames(["source.txt"])
        check(
            "finder-smart-tag-selection-delivered",
            pane.isShowingSmartResults && pane.selectedEntries.count == 1)
        check(
            "finder-smart-tag-actions-disabled",
            FileTag.Color.displayOrder.allSatisfy {
                commands.command("tags.toggle.\($0.rawValue)")?.isEnabled() == false
            } && commands.command("tags.clear")?.isEnabled() == false)
        let labelValidation = NSMenuItem(
            title: "Fixture label", action: #selector(applyLabelFromMenu(_:)), keyEquivalent: "")
        check("finder-smart-label-disabled", !validateMenuItem(labelValidation))
        navigateRoot()
        let customized = FileContextMenuController()
        customized.menuOrder = ["files.compress", "files.open"]
        customized.hiddenItems = ["files.makeAlias"]
        check(
            "finder-customization-retained",
            (customized.menu.items.first?.representedObject as? String) == "files.compress"
                && !customized.menu.items.contains {
                    ($0.representedObject as? String) == "files.makeAlias"
                }
                && customized.menu.items.contains {
                    ($0.representedObject as? String) == "files.showPackageContents"
                })
        customized.hiddenItems = ["@tags"]
        check(
            "finder-hide-tags-also-hides-labels",
            !customized.menu.items.compactMap(\.submenu).contains {
                $0.items.contains { $0.representedObject is FileLabel }
            })
        // Distinct parents need independent listings. Verify actual selections after both land.
        let board = NSPasteboard.withUniqueName()
        let lead = root.appendingPathComponent("reveal-lead.txt")
        check("finder-reveal-fixture", fm.createFile(atPath: lead.path, contents: Data()))
        let revealURLs = [lead, target, package]
        board.writeObjects(revealURLs.map { $0 as NSURL })
        let received = FileServices.incomingFiles(board)
        check("finder-modern-services-input", received.map(\.path) == revealURLs.map(\.path))
        board.declareTypes([FileServices.filenamesType], owner: nil)
        board.setPropertyList(revealURLs.map(\.path), forType: FileServices.filenamesType)
        check(
            "finder-legacy-services-input",
            FileServices.incomingFiles(board).map(\.path) == revealURLs.map(\.path))
        board.releaseGlobally()
        let side = pane === leftTabs.activePane ? leftTabs : rightTabs
        setActiveSide(side, pane: pane)
        let previous = side.tabs
        revealExternalItems(received)
        check(
            "finder-multiple-reveal",
            settle {
                side.activePane === pane && side.tabCount == previous.count + 1
                    && Set(pane.selectedEntries.map(\.name)) == ["reveal-lead.txt", "Sample.app"]
                    && side.tabs.contains { candidate in
                        !previous.contains(where: { $0 === candidate })
                            && candidate.selectedEntries.map(\.name) == ["target.txt"]
                    }
            })
        // exit() does not run defer blocks; dispose the known fixture before exiting.
        try? fm.removeItem(at: root)
        finish()
    }
}
#endif
