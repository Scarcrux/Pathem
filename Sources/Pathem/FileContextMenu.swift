import AppKit
import PathemEngine
import UniformTypeIdentifiers

/// The single file/selection context menu, shared by every pane view (list, icon, gallery,
/// column, tree) so the five can never drift apart. Add an item here once and it appears in all of
/// them. Each view owns an instance, points `selectedURLs` at its own selection, and assigns
/// `menu` to its table/collection. The standard items act through the responder chain
/// (`BrowserViewController.performMenuCommand`); only the live "Open With" apps target this
/// controller, which the owning view keeps alive.
@MainActor
final class FileContextMenuController: NSObject, NSMenuDelegate {
    /// Command ids the user hid in Settings; rebuilds the menu when it changes.
    var hiddenItems: Set<String> = [] {
        didSet {
            // AppKit draws Services itself, outside this menu, whenever a view answers its
            // requestor query; hiding the "Services" entry makes the views stop answering.
            FileServices.enabledInContextMenus = !hiddenItems.contains("@services")
            if oldValue != hiddenItems { rebuild() }
        }
    }
    /// The user's saved entry order (command ids + submenu tokens); empty = default.
    var menuOrder: [String] = [] {
        didSet { if oldValue != menuOrder { rebuild() } }
    }
    /// The current selection as file URLs (location-aware). Set by the owning view.
    var selectedURLs: () -> [URL] = { [] }
    /// The pane's current folder, so folder-scoped actions (Empty Trash) can show with nothing
    /// selected. Set by the owning view.
    var currentFolder: () -> URL? = { nil }
    /// Whether the selection holds a folder the automatic size walk skipped. Set by the list.
    var canCalculateSize: () -> Bool = { false }

    /// The shared context menu; assign to a view's `menu`.
    let menu = NSMenu()
    private let openWithMenu = NSMenu()

    private static let archiveCommandIDs: Set<String> = [
        "files.extract", "files.extractHere", "files.extractTo",
    ]

    /// The default order of the menu's entries: command ids plus submenu tokens.
    /// Separators aren't listed; they're auto-inserted between groups (see `group`).
    static let defaultEntries: [String] = [
        "files.open", "files.openInNewTab", "files.openInThisPane", "files.openInOtherPane",
        "@openWith",
        "files.showPackageContents", "view.quickLook", "files.showOriginal",
        "files.trash", "files.putBack", "files.deleteImmediately", "files.emptyTrash",  // near the top, set apart, like Finder
        "files.getInfo", "files.calculateSize", "files.share", "files.download", "files.offload",
        "files.combineCloudFolder",
        "files.reveal",
        "files.revealInPathem", "files.pinToFolderTree", "files.ejectVolume",
        "files.setDesktopPicture", "files.rename",
        "@tags",
        "files.newFolder", "files.newFolderWithSelection", "files.newFile",
        "files.duplicate", "files.makeAlias", "files.copy", "files.copyPath", "files.copyName",
        "files.cut", "files.paste",
        "files.compress", "files.compress7z",
        "files.extract", "files.extractHere", "files.extractTo",
        "files.createTorrent", "files.addToTorrents", "files.copyMagnetLink",
        "@view", "@arrange", "@sort", "view.options",
        "tools.runShortcut", "@services",
    ]

    private static let viewCommands: [(id: String, title: String)] = [
        ("view.asList", L("bvc.cmd.asList", "as List")),
        ("view.asIcons", L("bvc.cmd.asIcons", "as Icons")),
        ("view.asGallery", L("bvc.cmd.asGallery", "as Gallery")),
        ("view.asColumn", L("bvc.cmd.asColumns", "as Columns")),
        ("view.asTree", L("bvc.cmd.asTree", "as Tree")),
    ]
    private static let arrangeCommands: [(id: String, title: String)] =
        ViewFormat.GroupKey.allCases.map { ($0.commandID, $0.localizedTitle) }
    private static let sortCommands: [(id: String, title: String)] =
        ViewFormat.SortKey.allCases.map { ($0.commandID, $0.localizedTitle) }

    /// Entries whose commands act only on selected items. With nothing selected (the empty-space
    /// menu) they are hidden, not greyed out; the folder-level entries (Get Info and Reveal in
    /// Finder fall back to the folder shown, New Folder, New File, Paste, Copy Path / Name, View,
    /// Group By, Sort By, View Options, Eject, Empty Trash) stay. Calculate Size is not listed: its
    /// own rule (a selected folder the size walk skipped) already implies a selection.
    private static let selectionOnlyEntries: Set<String> = [
        "files.open", "files.openInNewTab", "files.openInThisPane", "files.openInOtherPane",
        "@openWith", "files.showPackageContents", "view.quickLook", "files.showOriginal",
        "files.trash", "files.putBack", "files.deleteImmediately",
        "files.share", "files.revealInPathem", "files.setDesktopPicture",
        "files.rename", "@tags", "files.newFolderWithSelection", "files.duplicate",
        "files.makeAlias", "files.copy", "files.cut", "files.compress", "files.compress7z",
        "files.extract", "files.extractHere", "files.extractTo", "files.createTorrent",
        "files.addToTorrents", "files.copyMagnetLink", "tools.runShortcut",
    ]

    /// The group an entry belongs to. A separator is auto-inserted wherever the group changes
    /// between two visible entries, so reordering keeps sensible dividers with no manual
    /// separator management.
    private static func group(_ token: String) -> Int {
        switch token {
        case "files.trash", "files.putBack", "files.deleteImmediately", "files.emptyTrash":
            return 5  // set apart, like Finder
        case "@tags": return 1
        case "@view", "@arrange", "@sort", "view.options", "tools.runShortcut", "@services":
            return 7
        case "files.newFolder", "files.newFolderWithSelection", "files.newFile": return 2
        case "files.duplicate", "files.makeAlias", "files.copy", "files.copyPath", "files.copyName",
            "files.cut", "files.paste":
            return 3
        case "files.compress", "files.compress7z", "files.extract", "files.extractHere",
            "files.extractTo":
            return 4
        case "files.createTorrent", "files.addToTorrents", "files.copyMagnetLink": return 6  // torrent actions
        default: return 0  // open / info / rename actions
        }
    }

    /// The display title for any entry token (a command or a submenu), for the editor.
    static func title(for token: String) -> String {
        switch token {
        case "@openWith": return L("list.openWith", "Open With")
        case "@tags": return L("list.tags", "Tags")
        case "@view": return L("menu.view", "View")
        case "@arrange": return L("viewchoice.groupBy", "Group By")
        case "@sort": return L("viewchoice.sortBy", "Sort By")
        case "@services": return L("menu.services", "Services")
        default:
            return Dictionary(uniqueKeysWithValues: hideableCommands.map { ($0.id, $0.title) })[
                token]
                ?? token
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }
    /// Metadata-only capability checks: do not resolve aliases or launch packages to build a menu.
    static func isPackage(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage == true
    }
    static func isLink(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
        return values?.isAliasFile == true || values?.isSymbolicLink == true
    }
    private static func isImage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image)
            ?? false
    }
    private static let trashDir =
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
        .standardizedFileURL.path
    private static let trashPrefix = trashDir + "/"
    private static func isInTrash(_ url: URL) -> Bool { url.path.hasPrefix(trashPrefix) }
    /// True when `url` is the Trash folder itself (so Empty Trash can show on its background).
    static func isTrashFolder(_ url: URL?) -> Bool { url?.standardizedFileURL.path == trashDir }

    /// The New Folder with Selection title, pluralized with the live selection count (Finder
    /// shows "(3 Items)"). Shared by the context menu and the File menu.
    static func newFolderWithSelectionTitle(count: Int) -> String {
        switch count {
        case 0: return L("bvc.newFolderWithSelectionAction", "New Folder with Selection")
        case 1: return L("cmenu.nfws.one", "New Folder with Selection (1 Item)")
        default:
            return String(
                format: L("cmenu.nfws.many", "New Folder with Selection (%d Items)"), count)
        }
    }

    /// The flat list of hideable commands, used by the Settings toggles and the smoke-test
    /// icon check. The single source of truth for what the menu can contain.
    static let hideableCommands: [(id: String, title: String)] = [
        ("files.open", L("common.open", "Open")),
        ("files.showPackageContents", L("bvc.cmd.showPackageContents", "Show Package Contents")),
        ("view.quickLook", L("bvc.cmd.quickLook", "Quick Look")),
        ("files.showOriginal", L("bvc.cmd.showOriginal", "Show Original")),
        ("files.makeAlias", L("bvc.cmd.makeAlias", "Make Alias")),
        ("files.compress", L("bvc.cmd.compress", "Compress")),
        ("files.compress7z", L("bvc.cmd.compress7z", "Compress to 7-Zip")),
        ("files.openInNewTab", L("bvc.cmd.openInNewTab", "Open in New Tab")),
        ("files.openInThisPane", L("bvc.cmd.openInThisPane", "Open in This Pane")),
        ("files.openInOtherPane", L("bvc.cmd.openInOtherPane", "Open in Other Pane")),
        ("files.getInfo", L("list.getInfo", "Get Info")),
        ("files.calculateSize", L("bvc.cmd.calculateSize", "Calculate Size")),
        ("files.download", L("list.download", "Download Now")),
        ("files.offload", L("bvc.cmd.offload", "Remove Download")),
        ("files.combineCloudFolder", L("cloudCombine.command", "Combine iCloud Folder…")),
        ("files.share", L("list.share", "Share…")),
        ("tools.runShortcut", L("bvc.cmd.runShortcut", "Run Shortcut on Selection…")),
        ("files.reveal", L("list.revealInFinder", "Reveal in Finder")),
        ("files.revealInPathem", L("list.revealInPathem", "Reveal in Pathem")),
        ("files.pinToFolderTree", L("bvc.cmd.pinFolderTree", "Pin to Folder Tree")),
        ("files.ejectVolume", L("bvc.cmd.ejectVolume", "Eject Volume")),
        ("files.setDesktopPicture", L("bvc.cmd.setDesktopPicture", "Set Desktop Picture")),
        ("files.rename", L("list.rename", "Rename…")),
        ("files.trash", L("list.moveToTrash", "Move to Trash")),
        ("files.putBack", L("bvc.cmd.putBack", "Put Back")),
        ("files.deleteImmediately", L("bvc.cmd.deleteImmediately", "Delete Immediately")),
        ("files.emptyTrash", L("bvc.cmd.emptyTrash", "Empty Trash")),
        ("files.newFolder", L("list.newFolder", "New Folder")),
        (
            "files.newFolderWithSelection",
            L("bvc.newFolderWithSelectionAction", "New Folder with Selection")
        ),
        ("files.newFile", L("bvc.cmd.newFile", "New File")),
        ("files.duplicate", L("bvc.cmd.duplicate", "Duplicate")),
        ("files.copy", L("list.copy", "Copy")),
        ("files.copyPath", L("bvc.cmd.copyPath", "Copy Path")),
        ("files.copyName", L("bvc.cmd.copyName", "Copy Name")),
        ("files.cut", L("list.cut", "Cut")),
        ("files.paste", L("list.paste", "Paste")),
        ("files.extract", L("bvc.cmd.extract", "Extract")),
        ("files.extractHere", L("bvc.cmd.extractHere", "Extract Here")),
        ("files.extractTo", L("bvc.cmd.extractTo", "Extract to Folder…")),
        ("files.createTorrent", L("bvc.cmd.createTorrent", "Create Torrent…")),
        ("files.addToTorrents", L("bvc.cmd.addToTorrents", "Add to Torrents")),
        ("files.copyMagnetLink", L("bvc.cmd.copyMagnetLink", "Copy Magnet Link")),
        ("view.options", L("viewopts.title", "View Options") + "…"),
    ]

    override init() {
        super.init()
        menu.delegate = self
        openWithMenu.delegate = self
        rebuild()
    }

    private func rebuild() {
        menu.removeAllItems()
        let titles = Dictionary(
            uniqueKeysWithValues: Self.hideableCommands.map { ($0.id, $0.title) })
        var lastGroup: Int?
        for token in ContextMenuLayout.ordered(default: Self.defaultEntries, user: menuOrder) {
            if token == "@services" { continue }  // drawn by AppKit, not by this menu (see below)
            if hiddenItems.contains(token) { continue }  // user hid this entry
            let g = Self.group(token)
            if let lastGroup, lastGroup != g { menu.addItem(.separator()) }  // divide groups
            switch token {
            case "@openWith":
                // A submenu populated live in menuNeedsUpdate with the apps for the selection.
                let openWith = NSMenuItem(
                    title: L("list.openWith", "Open With"), action: nil, keyEquivalent: "")
                openWith.representedObject = token
                openWith.image = MenuIcons.image("app.dashed")
                openWith.submenu = openWithMenu
                menu.addItem(openWith)
            case "@tags":
                let tags = makeTagsItem()
                tags.representedObject = token
                menu.addItem(tags)
            case "@view", "@arrange", "@sort":
                let parent = NSMenuItem(
                    title: Self.title(for: token), action: nil, keyEquivalent: "")
                parent.representedObject = token
                parent.image = MenuIcons.image(token == "@view" ? "eye" : "rectangle.3.group")
                let submenu = NSMenu(title: parent.title)
                for command in token == "@view"
                    ? Self.viewCommands
                    : (token == "@sort" ? Self.sortCommands : Self.arrangeCommands)
                {
                    let item = NSMenuItem(
                        title: command.title,
                        action: #selector(BrowserViewController.performMenuCommand(_:)),
                        keyEquivalent: "")
                    item.representedObject = command.id
                    item.image = MenuIcons.image(forCommand: command.id)
                    submenu.addItem(item)
                }
                parent.submenu = submenu
                menu.addItem(parent)
            default:
                guard let title = titles[token] else { continue }  // unknown id: skip
                let item = NSMenuItem(
                    title: title, action: #selector(BrowserViewController.performMenuCommand(_:)),
                    keyEquivalent: "")
                item.representedObject = token
                item.image = MenuIcons.image(forCommand: token)
                menu.addItem(item)
            }
            lastGroup = g
        }
    }

    private func makeTagsItem() -> NSMenuItem {
        let tags = NSMenuItem(title: L("list.tags", "Tags"), action: nil, keyEquivalent: "")
        tags.image = MenuIcons.image("tag")
        let tagsMenu = NSMenu()
        tagsMenu.identifier = Self.tagsMenuID
        tagsMenu.delegate = self
        for color in FileTag.Color.displayOrder {
            let item = NSMenuItem(
                title: TagColors.label(color),
                action: #selector(BrowserViewController.performMenuCommand(_:)),
                keyEquivalent: "")
            item.representedObject = "tags.toggle.\(color.rawValue)"
            item.image = TagColors.dot(color)
            tagsMenu.addItem(item)
        }
        tagsMenu.addItem(.separator())
        // Reuse the same Finder-compatible named labels already offered in File > Label.
        for label in TagListStore.list.labels {
            let item = NSMenuItem(
                title: label.name, action: #selector(BrowserViewController.applyLabelFromMenu(_:)),
                keyEquivalent: "")
            item.representedObject = label
            item.image = TagColors.dot(label.color)
            tagsMenu.addItem(item)
        }
        tagsMenu.addItem(.separator())
        let newTag = NSMenuItem(
            title: L("tags.new", "New Tag…"),
            action: #selector(BrowserViewController.performMenuCommand(_:)), keyEquivalent: "")
        newTag.representedObject = "tags.new"
        tagsMenu.addItem(newTag)
        // Filled from the selection each time the menu opens: any tag on it can be removed.
        let removeItem = NSMenuItem(
            title: L("tags.removeMenu", "Remove Tag"), action: nil, keyEquivalent: "")
        let removeMenu = NSMenu()
        removeMenu.identifier = Self.removeTagMenuID
        removeMenu.delegate = self
        removeItem.submenu = removeMenu
        tagsMenu.addItem(removeItem)
        let clear = NSMenuItem(
            title: L("list.clearTags", "Clear Tags"),
            action: #selector(BrowserViewController.performMenuCommand(_:)), keyEquivalent: "")
        clear.representedObject = "tags.clear"
        tagsMenu.addItem(clear)
        tags.submenu = tagsMenu
        return tags
    }

    // MARK: - NSMenuDelegate

    static let removeTagMenuID = NSUserInterfaceItemIdentifier("pathem.removeTagMenu")
    static let tagsMenuID = NSUserInterfaceItemIdentifier("pathem.tagsMenu")

    func menuNeedsUpdate(_ menu: NSMenu) {
        // The menu itself is built once, so the tag list part is refreshed each time Tags opens.
        if menu.identifier == Self.tagsMenuID {
            if let firstSeparator = menu.items.firstIndex(where: \.isSeparatorItem) {
                for item in menu.items where item.representedObject is FileLabel {
                    menu.removeItem(item)
                }
                for (offset, label) in TagListStore.list.labels.enumerated() {
                    let item = NSMenuItem(
                        title: label.name,
                        action: #selector(BrowserViewController.applyLabelFromMenu(_:)),
                        keyEquivalent: "")
                    item.representedObject = label
                    item.image = TagColors.dot(label.color)
                    menu.insertItem(item, at: firstSeparator + 1 + offset)
                }
            }
        }
        if menu.identifier == Self.removeTagMenuID {
            menu.removeAllItems()
            let tags = FileTags.union(of: Array(selectedURLs().prefix(500)))
            for tag in tags {
                let item = NSMenuItem(
                    title: tag.name, action: #selector(BrowserViewController.removeTagFromMenu(_:)),
                    keyEquivalent: "")
                item.representedObject = tag.name
                item.image = TagColors.dot(tag.color)
                menu.addItem(item)
            }
            if tags.isEmpty {
                let none = NSMenuItem(
                    title: L("tags.noneToRemove", "No Tags"), action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
            return
        }
        if menu.items.contains(where: { $0.representedObject is FileLabel }) {
            let urls = selectedURLs()
            let tags = urls.prefix(2000).map { FileTags.tags(of: $0) }
            for item in menu.items {
                let matches: [Bool]
                if let label = item.representedObject as? FileLabel {
                    matches = tags.map {
                        $0.contains { $0.name.caseInsensitiveCompare(label.name) == .orderedSame }
                    }
                } else if let id = item.representedObject as? String, id.hasPrefix("tags.toggle."),
                    let raw = Int(id.dropFirst("tags.toggle.".count)),
                    let color = FileTag.Color(rawValue: raw)
                {
                    matches = tags.map { $0.contains { $0.color == color } }
                } else {
                    continue
                }
                let any = matches.contains(true)
                // Do not claim an all-selected checkmark based only on a bounded sample.
                let all = !matches.isEmpty && matches.allSatisfy { $0 } && urls.count <= 2000
                item.state = all ? .on : (any ? .mixed : .off)
            }
            return
        }
        if menu === self.menu {
            // Right-click already moved the selection to the clicked item, so this is current.
            let urls = selectedURLs()
            let count = urls.count
            // The per-URL flag scans (some stat the file, e.g. isInTrash) are bounded to a sample
            // so right-clicking a 100k-item selection doesn't hang the menu; the archive/trash/
            // torrent actions tolerate a mixed selection past the sample.
            let sample = urls.prefix(2000)
            let showArchive = sample.contains { Archiver.canExtract($0) }
            let singleFolder = count == 1 && Self.isDirectory(urls[0])
            let inTrash = !urls.isEmpty && sample.allSatisfy { Self.isInTrash($0) }
            let cloud = CloudItemActions(urls: Array(sample))
            let allTorrents =
                !urls.isEmpty && sample.allSatisfy { $0.pathExtension.lowercased() == "torrent" }
            for item in menu.items {
                guard let id = item.representedObject as? String else { continue }
                if Self.selectionOnlyEntries.contains(id) {
                    item.isHidden = urls.isEmpty  // nothing to act on: hide rather than grey out
                    if urls.isEmpty { continue }  // with a selection the rules below refine this
                }
                switch id {
                case "@view", "@arrange", "@sort":
                    item.isHidden = !urls.isEmpty  // directory controls belong to the background
                case "view.options":
                    item.isHidden = !urls.isEmpty  // a folder-level action, like View and Sort By
                case "files.ejectVolume":
                    // The folder shown (nothing selected) or the selected volume's root; the same
                    // test as the sidebar's Eject (SidebarController.volumeIsEjectable).
                    if count == 0 {
                        item.isHidden =
                            self.currentFolder().flatMap {
                                SidebarController.ejectableVolume(containing: $0)
                            } == nil
                    } else {
                        item.isHidden =
                            !(count == 1
                            && SidebarController.ejectableVolume(rootedAt: urls[0]) != nil)
                    }
                case "files.download", "files.offload":
                    // iCloud items only, by the one rule the commands' enabled state also uses.
                    item.isHidden =
                        id == "files.download"
                        ? !cloud.showsDownloadNow : !cloud.showsRemoveDownload
                case "files.combineCloudFolder":
                    let source = count == 1 ? urls.first : (count == 0 ? currentFolder() : nil)
                    let destination = source.flatMap {
                        CloudFolderCombine.destination(
                            for: $0, in: CloudFolderCombine.cloudDriveRoot)
                    }
                    item.isHidden = destination == nil
                    if let destination {
                        item.title = BrowserViewController.cloudFolderCombineTitle(
                            destination: destination)
                    }
                case "files.showPackageContents":
                    item.isHidden = !(count == 1 && Self.isPackage(urls[0]))
                case "files.showOriginal":
                    item.isHidden = !(count == 1 && Self.isLink(urls[0]))
                case "files.compress", "files.compress7z", "files.makeAlias", "view.quickLook":
                    item.isHidden = urls.isEmpty
                case _ where Self.archiveCommandIDs.contains(id):
                    item.isHidden = !showArchive
                case "files.newFolderWithSelection":
                    // Only meaningful with a selection; show a live count when there is one.
                    item.isHidden = urls.isEmpty
                    item.title = Self.newFolderWithSelectionTitle(count: urls.count)
                case "files.openInNewTab":
                    item.isHidden = !singleFolder
                case "files.openInThisPane":
                    // A PDF/image to view in the current pane (a folder just opens); single selection.
                    item.isHidden = !(count == 1 && DocumentPreviewView.isViewable(urls[0]))
                case "files.openInOtherPane":
                    // A folder (browse there) or a PDF/image (view in place); single selection only.
                    item.isHidden =
                        !(count == 1 && (singleFolder || DocumentPreviewView.isViewable(urls[0])))
                case "files.share":
                    item.isHidden = urls.isEmpty
                case "files.calculateSize":
                    // Only for folders the automatic size walk skipped (caches and the like).
                    item.isHidden = !canCalculateSize()
                case "files.setDesktopPicture":
                    item.isHidden = !(urls.count == 1 && Self.isImage(urls[0]))
                case "files.putBack", "files.deleteImmediately":
                    item.isHidden = !inTrash  // act on the trashed selection
                case "files.emptyTrash":
                    // Empties the whole Trash, not a selection: show it whenever this pane is the
                    // Trash, even with nothing selected (Finder's background-menu gesture).
                    item.isHidden = !(inTrash || Self.isTrashFolder(self.currentFolder()))
                case "files.addToTorrents", "files.copyMagnetLink":
                    item.isHidden = !allTorrents  // only for .torrent selections
                case "files.createTorrent":
                    item.isHidden = urls.count != 1  // make a torrent from one file/folder
                case "files.pinToFolderTree":
                    // A folder (or the folder on screen, from the background menu); never files.
                    item.isHidden = !(singleFolder || urls.isEmpty)
                case "files.revealInPathem":
                    // Only meaningful when the selection lives outside the folder on screen (search,
                    // smart folders, flat view, recents). In a normal listing you're already in its
                    // folder, so revealing in place is a no-op -- hide it there.
                    let here = self.currentFolder()?.standardizedFileURL
                    item.isHidden =
                        urls.isEmpty
                        || (here != nil
                            && urls.allSatisfy {
                                $0.deletingLastPathComponent().standardizedFileURL == here
                            })
                default:
                    break
                }
            }
            refreshExtrasItems(menu, urls: urls)
            Self.tidySeparators(menu)  // hide dividers left dangling by the hides above
            return
        }
        guard menu === openWithMenu else { return }
        populateOpenWith(menu)
    }

    /// Hide separators that are leading, trailing, or adjacent to another separator once the
    /// conditional items above are hidden, so the menu never shows a dangling or doubled
    /// divider (e.g. the archive divider when nothing extractable is selected).
    private static func tidySeparators(_ menu: NSMenu) {
        var pending: NSMenuItem?  // a separator with a visible item before it, awaiting one after
        var sawVisibleSinceSeparator = false
        for item in menu.items {
            if item.isSeparatorItem {
                item.isHidden = true  // hidden until a following visible item justifies it
                pending = sawVisibleSinceSeparator ? item : pending
                sawVisibleSinceSeparator = false
            } else if !item.isHidden {
                pending?.isHidden = false  // a visible item follows: keep the pending divider
                pending = nil
                sawVisibleSinceSeparator = true
            }
        }
    }

    /// Fill the Open With submenu with the apps that can open the selection (default first),
    /// plus "Other…" and "Always Open With…".
    private func populateOpenWith(_ menu: NSMenu) {
        menu.removeAllItems()
        func disabled(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        guard let first = selectedURLs().first else {
            disabled(L("list.noSelection", "No selection"))
            return
        }
        // LaunchServices hands these back in an arbitrary order, so an app that only claims a
        // catch-all (Adobe Illustrator for a .txt) can sit near the top. Rank by how well each app
        // actually fits the file's type -- exact-type claims above broad ones -- with the OS default
        // pinned first. See OpenWithRanker.
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: first)
        let apps = OpenWithRanker.ranked(
            apps: NSWorkspace.shared.urlsForApplications(toOpen: first), for: first,
            defaultApp: preferred)
        guard !apps.isEmpty else {
            disabled(L("list.noApplications", "No applications"))
            return
        }
        for app in apps {
            let item = NSMenuItem(
                title: FileManager.default.displayName(atPath: app.path),
                action: #selector(openWithApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            // Copy before resizing: mutating the shared cached icon corrupts it process-wide.
            let icon = (NSWorkspace.shared.icon(forFile: app.path).copy() as? NSImage) ?? NSImage()
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let other = NSMenuItem(
            title: L("list.other", "Other…"), action: #selector(openWithOther(_:)),
            keyEquivalent: "")
        other.target = self
        menu.addItem(other)
        // Setting a persistent/scoped default is owned by BrowserViewController (opener rules),
        // reached through the responder chain.
        let setDefault = NSMenuItem(
            title: L("list.alwaysOpenWith", "Always Open With…"),
            action: #selector(BrowserViewController.setDefaultOpener(_:)), keyEquivalent: "")
        menu.addItem(setDefault)
    }

    @objc private func openWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.open(
            urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func openWithOther(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let app = panel.url else { return }
        let urls = selectedURLs()
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.open(
            urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    private static let extrasMenuItem = NSUserInterfaceItemIdentifier("PathemExtrasCommand")

    private func refreshExtrasItems(_ menu: NSMenu, urls: [URL]) {
        for item in menu.items where item.identifier == Self.extrasMenuItem {
            menu.removeItem(item)
        }
        guard !urls.isEmpty, urls.count <= ExtensionKitProtocol.maximumColumnBatch,
            urls.allSatisfy({ $0.isFileURL && !Self.isDirectory($0) })
        else { return }
        for command in ExtrasContributions.menuCommands {
            let item = NSMenuItem(
                title: command.title, action: #selector(runExtrasMenuCommand(_:)), keyEquivalent: ""
            )
            item.identifier = Self.extrasMenuItem
            item.target = self
            item.representedObject = command.id
            menu.addItem(item)
        }
    }

    @objc private func runExtrasMenuCommand(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String,
            let command = ExtrasContributions.menuCommands.first(where: { $0.id == id }),
            let identity = ExtrasContributions.identity,
            let browser = NSApp.target(
                forAction: #selector(BrowserViewController.performMenuCommand(_:)),
                to: nil, from: item) as? BrowserViewController
        else { return }
        browser.runExtensionKitCommand(
            command, from: identity, title: item.title, urls: selectedURLs())
    }

}
