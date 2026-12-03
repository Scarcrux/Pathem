import AppKit
import PathemEngine
import UniformTypeIdentifiers

/// The file list: a view-based `NSTableView` driven directly by an array of
/// `FileEntry` value types (DESIGN.md §4). View-based + fixed row height + cell
/// recycling is what lets the list render 100k+ (here 1M) rows without
/// materializing them all — the table only asks for the rows it is about to
/// show. `cellRequests` instruments exactly that for the Gate A proof.
@MainActor
final class FileListController: NSObject, NSTableViewDataSource, NSTableViewDelegate,
    NSMenuDelegate,
    NSTextFieldDelegate
{
    let scrollView = NSScrollView()
    let tableView = KeyTableView()
    private let placeholder = NSTextField(labelWithString: "")

    private(set) var entries: [FileEntry] = []

    // MARK: - Arrange By (grouping)
    //
    // `entries` stays the ungrouped, sorted source of truth. `displayRows` is the table's
    // actual rows: header + item rows when grouping, or 1:1 identity items when not (so the
    // ungrouped path is byte-for-byte unchanged). Everything that maps a table row to an entry
    // goes through entryIndex(forRow:); everything that maps an entry to a row uses
    // rows(forNames:).
    private var groupKey: ViewFormat.GroupKey = .none
    private var displayRows: [FileGrouping.Row] = []
    /// Reverse index entryIndex -> table row, rebuilt once with displayRows (O(n)). Avoids the
    /// O(n) firstIndex scan per lookup that made folder-size publishing and cut-marking O(n^2)
    /// on 100k-row folders.
    private var rowForEntry: [Int: Int] = [:]
    /// Group titles the user has collapsed (their items are hidden until re-expanded). Reset on
    /// navigation and on a group-key change, so it never carries stale titles across folders.
    private var collapsedGroups: Set<String> = []
    /// Item count per group title, from the full grouping (so a collapsed header still shows it).
    private var groupCounts: [String: Int] = [:]
    private func rebuildDisplayRows() {
        let full = FileGrouping.rows(
            entries, by: groupKey, now: Date(),
            tagColors: { [weak self] in
                self?.tagColors(for: $0) ?? []
            })
        var counts: [String: Int] = [:]
        var currentTitle = ""
        for row in full {
            switch row {
            case .header(let title):
                currentTitle = title
                counts[title] = 0
            case .item: counts[currentTitle, default: 0] += 1
            }
        }
        groupCounts = counts
        guard !collapsedGroups.isEmpty else {
            displayRows = full
            rebuildRowIndex()
            return
        }
        // Drop the item rows under any collapsed header, keeping the header itself.
        var result: [FileGrouping.Row] = []
        var hidingItems = false
        for row in full {
            if case .header(let title) = row {
                hidingItems = collapsedGroups.contains(title)
                result.append(row)
            } else if !hidingItems {
                result.append(row)
            }
        }
        displayRows = result
        rebuildRowIndex()
    }

    /// True when display rows are exactly the entries in order (no group headers, nothing
    /// collapsed), so table row == entry index and the reverse map is a pure identity.
    private var isFlatLayout: Bool { groupKey == .none }

    /// Rebuild the entryIndex -> row map from the current displayRows (grouping / collapse).
    /// In the flat (ungrouped) case row == entryIndex, so the map is a pure identity we skip
    /// building entirely -- otherwise a million-row folder rebuilt a million-entry dictionary on
    /// every reload, refresh, and filter keystroke.
    private func rebuildRowIndex() {
        rowForEntry.removeAll(keepingCapacity: true)
        guard !isFlatLayout else { return }
        for (row, dr) in displayRows.enumerated() {
            if case .item(let idx) = dr { rowForEntry[idx] = row }
        }
    }

    /// Toggle a group's collapsed state (from a click on its header), preserving the selection.
    private func toggleGroupCollapsed(_ title: String) {
        let names = Set(
            tableView.selectedRowIndexes.compactMap {
                entryIndex(forRow: $0).map { entries[$0].name }
            })
        if collapsedGroups.contains(title) {
            collapsedGroups.remove(title)
        } else {
            collapsedGroups.insert(title)
        }
        rebuildDisplayRows()
        tableView.reloadData()
        tableView.selectRowIndexes(rows(forNames: names), byExtendingSelection: false)
    }
    /// The entries index a table row shows, or nil for a group-header row.
    private func entryIndex(forRow row: Int) -> Int? {
        guard row >= 0, row < displayRows.count, case .item(let index) = displayRows[row] else {
            return nil
        }
        return index
    }
    #if DEBUG
    func debugMatrixFirstVisibleName() -> String? {
        let range = tableView.rows(in: tableView.visibleRect)
        guard range.location != NSNotFound else { return nil }
        for row in range.location..<(range.location + range.length) {
            if let index = entryIndex(forRow: row), entries.indices.contains(index) {
                return entries[index].name
            }
        }
        return nil
    }
    func debugMatrixTagsReady() -> Bool {
        guard let entry = entries.first(where: { $0.name == "Lofoten Dawn.jpg" }) else {
            return false
        }
        return tagCache[cacheKey(for: entry)]?.contains(.orange) == true
    }
    #endif
    /// The table row showing the entry at `index`, or nil if not currently displayed. O(1) via
    /// the reverse index (or the identity, when flat) instead of an O(n) scan of displayRows.
    private func row(forEntryIndex index: Int) -> Int? {
        if isFlatLayout { return (index >= 0 && index < displayRows.count) ? index : nil }
        return rowForEntry[index]
    }
    /// The table rows (item rows) whose entry name is in `names`.
    private func rows(forNames names: Set<String>) -> IndexSet {
        var set = IndexSet()
        for (row, displayRow) in displayRows.enumerated() {
            if case .item(let index) = displayRow, index < entries.count,
                names.contains(entries[index].name)
            {
                set.insert(row)
            }
        }
        return set
    }
    /// Change the grouping key, preserving the selection by name across the regroup.
    func setGroupKey(_ key: ViewFormat.GroupKey) {
        guard key != groupKey else { return }
        let selected = Set(selectedEntries.map(\.name))
        groupKey = key
        collapsedGroups.removeAll()  // titles differ per key; don't carry collapsed state across
        rebuildDisplayRows()
        tableView.reloadData()
        tableView.selectRowIndexes(rows(forNames: selected), byExtendingSelection: false)
    }

    /// Smoke: group by kind, select the first entry by name, and confirm headers appear and the
    /// table selection maps back to exactly that entry (the row<->entry mapping under grouping).
    func debugGroupedSelectionRoundTrips() -> Bool {
        guard let first = entries.first else { return true }
        let original = groupKey
        setGroupKey(.kind)
        select(name: first.name)
        let hasHeaders = displayRows.contains {
            if case .header = $0 { return true }
            return false
        }
        let mapped = selectedEntries.count == 1 && selectedEntries.first?.name == first.name
        let sameCount =
            displayRows.filter {
                if case .item = $0 { return true }
                return false
            }.count == entries.count
        setGroupKey(original)
        return hasHeaders && mapped && sameCount
    }

    /// Smoke: group by kind, collapse the first group, and confirm its items vanish from the
    /// display rows while the header stays; restore afterward.
    func debugCollapseHidesItems() -> Bool {
        let original = groupKey
        setGroupKey(.kind)
        let before = displayRows.count
        guard
            let headerRow = displayRows.firstIndex(where: {
                if case .header = $0 { return true }
                return false
            }),
            case .header(let title) = displayRows[headerRow]
        else {
            setGroupKey(original)
            return false
        }
        toggleGroupCollapsed(title)
        let after = displayRows.count
        let headerStays = displayRows.contains {
            if case .header(let t) = $0 { return t == title }
            return false
        }
        toggleGroupCollapsed(title)  // re-expand
        let restored = displayRows.count == before
        setGroupKey(original)
        return after < before && headerStays && restored
    }

    /// Count of `viewFor` calls — i.e. how many cell views the table has asked
    /// for. For a virtualized table this stays proportional to the visible
    /// window, never to `entries.count`.
    private(set) var cellRequests = 0

    /// Opened a row (double-click or Cmd-Down; Return now renames, matching Finder).
    var onOpen: ((FileEntry) -> Void)?
    /// This list's table became first responder (its pane became active).
    var onBecomeActive: (() -> Void)?
    /// User changed the sort by clicking a column header.
    var onSortChanged: ((ViewFormat.SortKey, Bool) -> Void)?
    /// The row selection changed (used to update the status bar).
    var onSelectionChanged: (() -> Void)?
    /// Right-drag flick phases, for the super-drag flick + swipe trail (PaneContentView).
    var onDragSession: ((DragSessionEvent) -> Void)?
    /// The user committed an in-place (Finder-style) rename; the pane performs it (+ undo).
    var onInlineRename: ((FileEntry, String) -> Void)?
    /// The item being edited in place, its display row, and a flag set when Esc abandoned the edit
    /// so committing doesn't rename.
    private var editingEntry: FileEntry?
    /// An async cosmetic refresh (tags, folder sizes, git badges, extended columns) tried to reload
    /// while an inline rename was open. Reloading recycles the editing cell and ends the edit (the
    /// New Folder "created but no rename" bug: a new folder's size refresh reloaded its row). We skip
    /// the reload and remember, then catch up once the edit ends.
    private var deferredCosmeticReload = false
    /// Reload for a cosmetic refresh, unless an inline rename is open (then defer to `editEnded`).
    private func cosmeticReload(rows: IndexSet? = nil, columns: IndexSet? = nil) {
        guard editingEntry == nil else {
            deferredCosmeticReload = true
            return
        }
        if let rows, let columns {
            tableView.reloadData(forRowIndexes: rows, columnIndexes: columns)
        } else {
            tableView.reloadData()
        }
    }
    /// Called after an inline rename ends (committed or cancelled): flush any cosmetic reload we held,
    /// rebuilding display rows (tag buckets may have arrived) and preserving the selection.
    private func editEnded() {
        guard deferredCosmeticReload else { return }
        deferredCosmeticReload = false
        let selected = Set(selectedEntries.map(\.name))
        rebuildDisplayRows()
        tableView.reloadData()
        tableView.selectRowIndexes(rows(forNames: selected), byExtendingSelection: false)
    }
    private var editingRow = -1
    private var renameCancelled = false
    private var suppressSortCallback = false
    /// Open a row on a single click (Finder's single-click mode).
    private var singleClickToOpen = false
    /// Underline the name under the pointer.
    private var underlineOnHover = false
    private var hoveredRow = -1
    private var hoverTrackingArea: NSTrackingArea?
    /// Row font size, applied per cell so a preference change takes effect on reload.
    private var listFontSize: CGFloat = 13
    /// Tag colors per file path, filled by an off-main read after each listing so
    /// the cell path never does a syscall. Reused across refreshes for names
    /// already read.
    private var tagCache: [String: [FileTag.Color]] = [:]
    /// Bumped on navigation / invalidation so a stale background tag read (from the
    /// previous folder) can't clobber the current one. NOT bumped per lazy batch, so
    /// two visible-window reads in the same folder both apply.
    private var tagReadGeneration = 0
    /// Paths whose tags a visible cell asked for but aren't cached yet, coalesced into
    /// one background batch so opening a million-row folder reads tags only for the
    /// rows actually on screen, not all 1M.
    private var pendingTagReads: Set<String> = []
    private var tagReadScheduled = false
    /// Values for the metadata-derived columns (dimensions, permissions, …), keyed by path,
    /// computed off-main only when such a column is visible.
    private var extendedInfo: [String: FileColumns.Extended] = [:]
    private var pendingExtendedReads = Set<String>()
    private var extendedReadScheduled = false
    #if DEBUG
    var debugExtendedCacheCount: Int { extendedInfo.count }
    var debugPendingExtendedReadCount: Int { pendingExtendedReads.count }
    var debugPendingTagReadCount: Int { pendingTagReads.count }
    private(set) var debugPreviewRequestCount = 0
    private(set) var debugExtendedReadRequests = 0

    /// Drive the real cell-rendering path without relying on a particular
    /// column being onscreen in the host window.
    func debugColumnText(_ columnID: String, entryName: String) -> String? {
        guard let index = entries.firstIndex(where: { $0.name == entryName }),
            let row = row(forEntryIndex: index),
            let column = tableView.tableColumn(withIdentifier: .init(columnID))
        else { return nil }
        return (self.tableView(tableView, viewFor: column, row: row) as? NSTableCellView)?
            .textField?.stringValue
    }
    #endif
    private let extrasColumns = ExtrasColumns()
    private var extendedGeneration = 0
    private let localMetadataGen = GenerationBox()
    private var localMetadataGeneration = 0
    /// Explicit provider boundary. An absolute device/server `entry.location`
    /// must never be interpreted as a path on the host (smart local results,
    /// which also have no directoryURL, still allow metadata).
    var allowsLocalMetadata = true {
        didSet {
            guard oldValue != allowsLocalMetadata else { return }
            localMetadataGeneration = localMetadataGen.bump()
            clearTagState()
            extendedGeneration += 1
            extendedInfo.removeAll(keepingCapacity: true)
            pendingExtendedReads.removeAll(keepingCapacity: true)
            previewFiles.removeAll(keepingCapacity: true)
            _ = sizeGen.bump()
            folderSizeCache.removeAll(keepingCapacity: true)
            forcedSizePaths.removeAll()
            refreshExtrasColumns()
        }
    }
    /// Git state per absolute path (set by the pane after an off-main `git status`).
    private var gitStates: [String: GitFileState] = [:]
    /// Folder sizes (Finder's "calculate all sizes"), computed off-main and cached.
    private var calculateFolderSizes = false
    private var folderSizeCache: [String: DirectorySize.Measurement] = [:]
    /// Skipped folders (caches, temporary, build output) the user asked to size anyway.
    private var forcedSizePaths: Set<String> = []
    /// Thread-safe generation so the background size walk can be cancelled (a new
    /// listing or disabling the option bumps it, stopping in-flight walks).
    private let sizeGen = GenerationBox()
    /// The folder these rows live in, so a dragged row maps to a file URL. nil
    /// while showing search results, which disables drag.
    var directoryURL: URL? {
        didSet {
            directoryPath = directoryURL?.path  // cached so cell keys avoid URL building
            if oldValue != directoryURL { extrasColumns.clear() }
        }
    }
    /// `directoryURL.path`, cached so per-cell cache lookups don't rebuild it.
    private var directoryPath: String?
    /// The folder used to resolve a row to a URL for actions like Open With. Set
    /// even during search (results are ranked from this folder), so those actions
    /// keep working when drag is disabled.
    var resolutionURL: URL?
    /// Files were dropped onto this list: copy (or move) them into this folder.
    var onDropFiles: ((_ urls: [URL], _ move: Bool, _ destination: URL?) -> Void)?
    /// Files were dropped onto another file (target): show a menu (group / archive / replace / here).
    var onDropOntoFile: ((_ dragged: [URL], _ target: URL) -> Void)?

    /// Entries currently selected in the table.
    var selectedEntries: [FileEntry] {
        tableView.selectedRowIndexes.compactMap { entryIndex(forRow: $0).map { entries[$0] } }
    }

    private let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true
        return f
    }()

    var onViewOptionsChanged: ((FolderViewOptions) -> Void)?
    private var deliveredViewOptions: FolderViewOptions?
    private var applyingViewOptions = false
    private lazy var inheritedColumns = tableView.tableColumns.filter { !$0.isHidden }.map {
        $0.identifier.rawValue
    }
    private lazy var inheritedWidths = Dictionary(
        uniqueKeysWithValues: tableView.tableColumns.map {
            ($0.identifier.rawValue, Double($0.width))
        })
    private var previewFiles: [ObjectIdentifier: String] = [:]

    func setViewOptions(_ options: FolderViewOptions) {
        guard deliveredViewOptions != options else { return }
        // Capture before the first override. A lazy RHS of `columns ?? inheritedColumns`
        // would otherwise initialize only on Reset and snapshot the override as its default.
        let fallbackColumns = inheritedColumns
        let fallbackWidths = inheritedWidths
        deliveredViewOptions = options
        applyingViewOptions = true
        defer { applyingViewOptions = false }
        reloadAppearancePreservingState {
            let visible = options.columns ?? fallbackColumns
            for column in tableView.tableColumns {
                column.isHidden = !visible.contains(column.identifier.rawValue)
                if let width = options.columnWidths?[column.identifier.rawValue] {
                    column.width = CGFloat(width)
                } else if let width = fallbackWidths[column.identifier.rawValue] {
                    column.width = CGFloat(width)
                }
            }
            for (position, id) in visible.enumerated() {
                if let index = tableView.tableColumns.firstIndex(where: {
                    $0.identifier.rawValue == id
                }), position < tableView.tableColumns.count {
                    tableView.moveColumn(index, toColumn: position)
                }
            }
        }
        refreshExtendedColumnsAsync()
    }

    /// The identifiers of the shown columns, left to right (for Export Listing).
    var visibleColumnIDs: [String] {
        tableView.tableColumns.filter { !$0.isHidden }.map { $0.identifier.rawValue }
    }

    private func rememberColumns() {
        guard !applyingViewOptions else { return }
        var options = FolderViewOptions()
        options.columns = tableView.tableColumns.filter { !$0.isHidden }.map {
            $0.identifier.rawValue
        }
        options.columnWidths = Dictionary(
            uniqueKeysWithValues: tableView.tableColumns.map {
                ($0.identifier.rawValue, Double($0.width))
            })
        onViewOptionsChanged?(options)
    }

    private var userIsAdjustingColumns: Bool {
        guard !tableView.inLiveResize, let event = NSApp.currentEvent else { return false }
        return [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type)
    }
    func tableViewColumnDidResize(_ notification: Notification) {
        if userIsAdjustingColumns { rememberColumns() }
    }
    func tableViewColumnDidMove(_ notification: Notification) {
        if userIsAdjustingColumns { rememberColumns() }
    }

    /// Apply the user's size (decimal/binary) and date (relative/short/medium) formats to the
    /// size and date columns.
    func setFormats(size: Preferences.SizeFormat, date: Preferences.DateDisplay) {
        reloadAppearancePreservingState {
            byteFormatter.countStyle = size == .binary ? .binary : .file
            switch date {
            case .relative:
                dateFormatter.dateStyle = .medium
                dateFormatter.timeStyle = .short
                dateFormatter.doesRelativeDateFormatting = true  // "Today" / "Yesterday"
            case .short:
                dateFormatter.dateStyle = .short
                dateFormatter.timeStyle = .short
                dateFormatter.doesRelativeDateFormatting = false
            case .medium:
                dateFormatter.dateStyle = .medium
                dateFormatter.timeStyle = .none
                dateFormatter.doesRelativeDateFormatting = false
            }
        }
    }

    /// Distinguishes each list's column-autosave key so concurrent panes don't share one.
    private static var instanceCount = 0

    private enum Column: String, CaseIterable {
        case name, size, kind, date, dateCreated, dateAccessed, ext, git, path
        case dimensions, permissions, owner, whereFrom, comment
        case dateAdded, tags, cloudStatus, sharedBy, modifiedBy, version
        case dateTaken, camera, duration, artist, album, pages, codec, bitRate
        var title: String {
            switch self {
            case .name: return L("list.columnName", "Name")
            case .size: return L("list.columnSize", "Size")
            case .kind: return L("list.columnKind", "Kind")
            case .date: return L("list.columnDate", "Date Modified")
            case .dateCreated: return L("list.columnDateCreated", "Date Created")
            case .dateAccessed: return L("list.columnDateAccessed", "Date Last Opened")
            case .ext: return L("list.columnExt", "Extension")
            case .git: return L("list.columnGit", "Git")
            case .path: return L("list.columnPath", "Path")
            case .dimensions: return L("list.columnDimensions", "Dimensions")
            case .permissions: return L("list.columnPermissions", "Permissions")
            case .owner: return L("list.columnOwner", "Owner")
            case .whereFrom: return L("list.columnWhereFrom", "Where From")
            case .comment: return L("list.columnComment", "Comment")
            case .dateAdded: return L("list.columnDateAdded", "Date Added")
            case .tags: return L("list.columnTags", "Tags")
            case .cloudStatus: return L("list.columnCloudStatus", "iCloud Status")
            case .sharedBy: return L("list.columnSharedBy", "Shared By")
            case .modifiedBy: return L("list.columnModifiedBy", "Last Modified By")
            case .version: return L("list.columnVersion", "Version")
            case .dateTaken: return L("list.columnDateTaken", "Date Taken")
            case .camera: return L("list.columnCamera", "Camera")
            case .duration: return L("list.columnDuration", "Duration")
            case .artist: return L("list.columnArtist", "Artist")
            case .album: return L("list.columnAlbum", "Album")
            case .pages: return L("list.columnPages", "Pages")
            case .codec: return L("list.columnCodec", "Codec")
            case .bitRate: return L("list.columnBitRate", "Bit Rate")
            }
        }
        var width: CGFloat {
            switch self {
            case .name: return 240
            case .size: return 90
            case .kind: return 130
            case .date: return max(150, squeezeFloor)
            case .dateCreated, .dateAccessed: return 150
            case .ext: return 90
            case .git: return 56
            case .path: return 280
            case .dimensions, .permissions: return 110
            case .owner: return 120
            case .whereFrom: return 160
            case .comment: return 200
            case .dateAdded, .tags, .cloudStatus, .sharedBy, .modifiedBy, .version: return 150
            case .dateTaken: return 150
            case .camera, .artist, .album: return 150
            case .duration, .pages, .bitRate: return 90
            case .codec: return 100
            }
        }
        /// The width the column can be squeezed to before the list gives up and scrolls
        /// horizontally. Chosen so the value still reads (a truncated date beats a scrollbar).
        var squeezeFloor: CGFloat {
            switch self {
            case .name: return 120
            case .size: return 60
            case .kind: return 80
            case .date:
                let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
                // Reserve room for the sort indicator and the header cell's insets.
                return max(
                    100, ceil((title as NSString).size(withAttributes: [.font: font]).width) + 28)
            case .dateCreated, .dateAccessed: return 100
            case .ext: return 56
            case .git: return 44
            case .path: return 120
            case .dimensions: return 80
            case .permissions: return 84
            case .owner: return 80
            case .whereFrom, .comment: return 100
            case .dateAdded, .tags, .cloudStatus, .sharedBy, .modifiedBy, .version: return 100
            case .dateTaken, .camera, .artist, .album: return 100
            case .duration, .pages, .bitRate, .codec: return 64
            }
        }
        /// Only columns backed by a ViewFormat sort key get a clickable header.
        var isSortable: Bool {
            [
                .name, .kind, .size, .date, .dateCreated, .dateAccessed, .dateAdded, .tags,
                .dimensions, .dateTaken, .camera, .duration, .artist, .album, .pages, .codec,
                .bitRate,
            ].contains(self)
        }
        /// Shown by default; the rest are opt-in via the header menu (persisted).
        var defaultVisible: Bool { [.name, .size, .date].contains(self) }
        /// Metadata-derived columns whose values are computed off-main and cached.
        var isExtended: Bool {
            [
                .dimensions, .permissions, .owner, .whereFrom, .comment, .dateAccessed, .dateAdded,
                .tags,
                .cloudStatus, .sharedBy, .modifiedBy, .version,
                .dateTaken, .camera, .duration, .artist, .album, .pages, .codec, .bitRate,
            ].contains(self)
        }
    }

    static var viewOptionColumns: [(id: String, title: String)] {
        Column.allCases.map { ($0.rawValue, $0.title) }
    }

    override init() {
        super.init()
        configure()
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncExtrasColumns), name: ExtrasContributions.changed,
            object: nil)
        syncExtrasColumns()
        ThemeManager.shared.onChange(owner: self) { [weak self] in self?.refreshIcons() }
    }

    private func configure() {
        tableView.rowHeight = 24  // fixed height — required for cheap virtualization
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.style = .inset
        // Name flexes to fill the pane (see fitColumns, driven by the clip-view frame change);
        // the value columns stay fixed. We drive it ourselves because AppKit's column autoresize
        // doesn't reconcile oversized columns on first layout.
        tableView.columnAutoresizingStyle = .noColumnAutoresizing

        for column in Column.allCases {
            let col = NSTableColumn(identifier: .init(column.rawValue))
            col.title = column.title
            col.width = column.width
            // Name flexes down in narrow panes, and the value columns squeeze toward their
            // floors before any h-scrollbar appears (see fitColumns). Caps keep columns from
            // ballooning; floors double as the manual-resize minimum.
            col.minWidth = column.squeezeFloor
            switch column {
            case .size, .kind, .ext, .git: col.maxWidth = column.width + 40
            case .date, .dateCreated, .dateAccessed: col.maxWidth = 220
            default: break
            }
            col.sortDescriptorPrototype =
                column.isSortable ? NSSortDescriptor(key: column.rawValue, ascending: true) : nil
            col.isHidden = !column.defaultVisible  // Kind/Extension/Git/Path are opt-in
            tableView.addTableColumn(col)
        }
        // Let users reorder, resize, and show/hide columns; AppKit persists the layout
        // per instance (a unique name avoids multiple live tables stomping one shared
        // autosave key).
        tableView.allowsColumnReordering = true
        tableView.allowsColumnResizing = true
        Self.instanceCount += 1
        // v2: bump the autosave key so the previously-persisted (Date-stretched) column widths are
        // discarded and the sensible defaults above take effect.
        if !PathemApp.isAutomationLaunch {
            tableView.autosaveName = "PathemFileList.v3.\(Self.instanceCount)"
            tableView.autosaveTableColumns = true
        }
        let header = ThemedHeaderView(
            frame: tableView.headerView?.frame ?? NSRect(x: 0, y: 0, width: 100, height: 28))
        header.frozenColumnID = Self.frozenNameColumnID
        tableView.headerView = header
        tableView.frozenColumnID = Self.frozenNameColumnID
        tableView.headerView?.menu = makeHeaderMenu()

        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleDoubleClick)
        tableView.action = #selector(handleSingleClick)  // header collapse (+ single-click-open when on)
        tableView.onBecomeActive = { [weak self] in self?.onBecomeActive?() }
        tableView.onSuperDrag = { [weak self] event in self?.onDragSession?(event) }
        tableView.onDragExited = { [weak self] in self?.springLoader.cancel() }

        scrollView.documentView = tableView
        scrollView.verticalScroller = ThemedScroller()
        scrollView.hasVerticalScroller = true
        // Name flexes to fit the pane, so most of the time no horizontal bar appears
        // (autohidesScrollers). But once the visible columns outgrow the pane, Name clamps to its
        // minimum and the table genuinely overflows; without a scroller that overflow would be
        // unreachable.
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true

        // Flex the Name column to fill the pane whenever the pane resizes. Done off a clip-view
        // frame-change notification (not in layout()) so setting the column width can't re-enter
        // the layout pass.
        let clip = scrollView.contentView
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(fitColumns), name: NSView.frameDidChangeNotification,
            object: clip)
        // Frozen Name column: re-pin the visible rows when the list scrolls sideways.
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipScrolled), name: NSView.boundsDidChangeNotification,
            object: clip)
        NotificationCenter.default.addObserver(
            self, selector: #selector(columnResized(_:)),
            name: NSTableView.columnDidResizeNotification,
            object: tableView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(folderSizeSkipSettingsChanged),
            name: FolderSizeSkipSettings.changed, object: nil)

        contextMenu.selectedURLs = { [weak self] in self?.selectedFileURLs() ?? [] }
        tableView.servicesURLs = contextMenu.selectedURLs
        tableView.servicesAvailable = { [weak self] in self?.allowsLocalMetadata ?? false }
        contextMenu.currentFolder = { [weak self] in self?.directoryURL }
        contextMenu.canCalculateSize = { [weak self] in
            self?.canCalculateSelectedFolderSizes == true
        }
        tableView.menu = contextMenu.menu
        tableView.onBackgroundMenu = { [weak self] in self?.makeBackgroundMenu() }
        tableView.onMiddleClick = { [weak self] row in self?.middleClicked(row) }

        // Drag rows out (to Finder, the other pane, or the sidebar) and accept
        // file drops into this folder.
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        // Advertise every operation to other apps (effectAllowed = "all"), exactly as Finder
        // does. Some browser upload drop zones (e.g. Google Colab) gate acceptance on a broad
        // effectAllowed during dragover and silently refuse a copy-only drag. We never delete a
        // source on an outside move (no move-completion handler), so this stays non-destructive.
        tableView.setDraggingSourceOperationMask(.every, forLocal: false)

        placeholder.alignment = .center
        placeholder.textColor = .secondaryLabelColor
        placeholder.font = .systemFont(ofSize: 13)
        placeholder.maximumNumberOfLines = 0
        placeholder.lineBreakMode = .byWordWrapping
        placeholder.isHidden = true
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(placeholder)  // floats over the table, does not scroll
        NSLayoutConstraint.activate([
            placeholder.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            placeholder.widthAnchor.constraint(
                lessThanOrEqualTo: scrollView.widthAnchor, constant: -48),
        ])
    }

    /// A centered message shown over an empty or unreadable folder (nil hides it).
    func showPlaceholder(_ text: String?) {
        if let text {
            placeholder.stringValue = text
            placeholder.isHidden = false
        } else {
            placeholder.isHidden = true
        }
    }

    /// The right-click menu: thin bindings to the command registry (validated and
    /// dispatched by BrowserViewController, same as the menu bar).
    /// The command-backed items that may appear in the right-click menu (for the Settings
    /// toggles and the smoke icon check). The menu itself is built by the shared
    /// `FileContextMenuController`; this stays as the canonical list's public name.
    static var contextCommands: [(id: String, title: String)] {
        FileContextMenuController.hideableCommands
    }

    /// The one shared file context menu, used by every pane view so they never drift.
    private let contextMenu = FileContextMenuController()
    func setHiddenContextItems(_ ids: Set<String>) { contextMenu.hiddenItems = ids }
    func setContextMenuOrder(_ order: [String]) { contextMenu.menuOrder = order }

    /// The right-click menu for empty space: the same shared menu every other view shows with
    /// nothing selected (its hide rules show the folder-level entries: New Folder, New File,
    /// Paste, Copy Path / Name of the folder, Get Info, View / Group By / Sort By, View Options,
    /// Eject on an ejectable volume, Empty Trash in the Trash). nil for a remote or smart listing,
    /// so the normal item menu shows instead.
    private func makeBackgroundMenu() -> NSMenu? {
        guard directoryURL != nil else { return nil }
        return contextMenu.menu
    }

    private var colorRules = ColorRules()
    func setColorRules(_ rules: ColorRules) {
        guard rules != colorRules else { return }
        reloadAppearancePreservingState { colorRules = rules }
    }

    private var middleClickNewTab = false
    private var openInNewTabHandler: ((URL) -> Void)?
    func setMiddleClickOpensNewTab(_ enabled: Bool) { middleClickNewTab = enabled }
    func setOpenInNewTabHandler(_ handler: ((URL) -> Void)?) { openInNewTabHandler = handler }

    /// Middle-clicking a folder opens it in a new tab (when the preference is on).
    private func middleClicked(_ row: Int) {
        guard middleClickNewTab, let index = entryIndex(forRow: row) else { return }
        let entry = entries[index]
        guard entry.isDirectory else { return }
        openInNewTabHandler?(URL(fileURLWithPath: PaneItemKey.path(for: entry, in: directoryURL)))
    }

    /// Apply display preferences (density-derived row height, font size,
    /// alternating rows). Reloads so recycled cells pick up the new font.
    /// The configured alternating-rows setting, remembered so it can be restored when a folder
    /// background (which forces a uniform background) is cleared.
    private var configuredAlternating = true

    func applyStyle(rowHeight: CGFloat, fontSize: CGFloat, alternatingRows: Bool) {
        reloadAppearancePreservingState {
            listFontSize = fontSize
            configuredAlternating = alternatingRows
            tableView.rowHeight = rowHeight
            if backgroundColor == nil {
                tableView.usesAlternatingRowBackgroundColors =
                    alternatingRows && ThemeManager.shared.allowsSystemStripes
            }
        }
    }

    /// Appearance changes do not change row identity/order. A raw reload clears
    /// native selection on the verified SDK; keep its compact indexes and scroll
    /// without rebuilding the listing or scheduling unrelated metadata work.
    private func reloadAppearancePreservingState(_ update: () -> Void) {
        PaneAppearanceReload.table(tableView, in: scrollView, update: update)
        fitColumns()
    }

    /// The active folder-background color (nil = default). Kept so applyStyle doesn't re-enable
    /// alternating rows while a background is showing.
    private var backgroundColor: NSColor?

    func setBackgroundColor(_ color: NSColor?) {
        backgroundColor = color
        tableView.headerView?.needsDisplay = true  // ThemedHeaderView follows the theme
        if let color {
            let transparent = color.alphaComponent < 0.02  // a picture is behind; show through
            tableView.backgroundColor = transparent ? .clear : color
            scrollView.backgroundColor = transparent ? .clear : color
            scrollView.drawsBackground = !transparent
            tableView.usesAlternatingRowBackgroundColors = false  // uniform under a folder background
        } else {
            tableView.backgroundColor = ThemeManager.shared.contentBackground
            scrollView.backgroundColor = ThemeManager.shared.contentBackground
            scrollView.drawsBackground = true
            tableView.usesAlternatingRowBackgroundColors =
                configuredAlternating && ThemeManager.shared.allowsSystemStripes
        }
        refreshIcons()
    }

    /// Replace the listing. With `preserveState` (an in-place refresh: a sort, a
    /// file op, a watcher tick) the selection is restored by name and the scroll
    /// position is held, so a background metadata change cannot drag the viewport
    /// after a re-sorted selection. Only explicit sort/Reveal commands reveal it.
    /// Without it (navigation, search results) the view resets to the top.
    func refreshIcons() {
        reloadAppearancePreservingState {}
    }

    func setEntries(_ entries: [FileEntry], preserveState: Bool = false) {
        cancelInlineEdit()  // a reload recycles the editing cell; don't let it commit a partial name
        defer {
            refreshTagsAsync()  // read tag colors off the main thread, then redraw
            refreshFolderSizesAsync()  // and folder sizes if enabled
            refreshExtendedColumnsAsync()  // and any metadata columns that are shown
        }
        guard preserveState else {
            self.entries = entries
            clearTagState()  // a fresh folder: drop the previous folder's tags; visible rows re-read lazily
            collapsedGroups.removeAll()  // a fresh folder: don't carry collapsed titles across
            rebuildDisplayRows()
            tableView.reloadData()
            if !displayRows.isEmpty { tableView.scrollRowToVisible(0) }
            return
        }
        let selectedNames = Set(selectedEntries.map(\.name))
        let origin = scrollView.contentView.bounds.origin
        // A view that had no rows is being filled for the first time -- a fresh list built by a
        // view-mode swap. There is no scroll position worth preserving there, and restoring the
        // clip view's (not-yet-settled) origin is what left the list scrolled past the top, hiding
        // the folders that sort first. Show the top instead.
        let wasPopulated = !self.entries.isEmpty
        self.entries = entries
        rebuildDisplayRows()
        tableView.reloadData()
        // Re-tile now so the table's frame matches the new (possibly much smaller) row
        // count before we clamp and scroll. Right after reloadData the frame is still the
        // OLD height, so both our clamp and the clip view's own bounds constraint would use
        // a stale, too-large size, leaving the view stranded scrolled into empty space
        // below the remaining rows (the "panels scroll down after a change" bug).
        tableView.layoutSubtreeIfNeeded()
        if !selectedNames.isEmpty {
            // Always apply (an empty set clears a selection whose item vanished, instead of
            // leaving NSTableView's stale index-based highlight). Maps names to table rows,
            // which differ from entry indices when grouping is on.
            tableView.selectRowIndexes(rows(forNames: selectedNames), byExtendingSelection: false)
        }
        guard wasPopulated else {  // fresh list (view-mode swap): nothing to preserve, show the top
            if !displayRows.isEmpty { tableView.scrollRowToVisible(0) }
            return
        }
        // The legal top can be negative (the table header's adjusted inset).
        // Clamping it to zero shifts an otherwise stationary top viewport by
        // 28 points. Use AppKit's legal lower bound, retaining the existing
        // upper clamp: a listing shrunk below the viewport still returns to 0.
        let clip = scrollView.contentView
        let proposed = NSRect(origin: origin, size: clip.bounds.size)
        let minY = min(0, clip.constrainBoundsRect(proposed).minY)
        let maxY = max(0, tableView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: origin.x, y: min(max(origin.y, minY), maxY)))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - Scroll-clamp diagnostics (the shrink-while-scrolled regression check)

    /// Lay the list out at a fixed size so a headless scroll test has real geometry.
    func debugLayout(width: CGFloat, height: CGFloat) {
        scrollView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        scrollView.layoutSubtreeIfNeeded()
    }

    /// For the smoke test: list `entries` for `dir` at a bounded height and report how
    /// many tag reads got enqueued. Tags are read lazily for the visible window, so a
    /// big folder must enqueue on the order of the visible rows, not entries.count (the
    /// O(total-entries) getxattr regression). The background flush hasn't run yet under
    /// synchronous drive, so the pending set still holds exactly what was requested.
    func debugTagReadsEnqueued(listing entries: [FileEntry], in dir: URL, visibleHeight: CGFloat)
        -> Int
    {
        directoryURL = dir
        setEntries(entries, preserveState: false)
        debugLayout(width: 500, height: visibleHeight)
        tableView.layoutSubtreeIfNeeded()
        tableView.displayIfNeeded()
        return pendingTagReads.count
    }

    /// Scroll to the very bottom of the content (for the shrink test).
    func debugScrollToBottom() {
        let y = max(0, tableView.frame.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// The current vertical scroll offset (0 == top).
    func debugScrollOriginY() -> CGFloat { scrollView.contentView.bounds.origin.y }

    @objc private func handleDoubleClick() {
        guard let index = entryIndex(forRow: tableView.clickedRow) else { return }
        onOpen?(entries[index])
    }

    /// Begin a Finder-style in-place edit of the single selected row's name. The row's name field,
    /// normally a label, is flipped editable and focused with the base name (sans extension)
    /// selected. Returns false if it can't start, so the pane falls back to the rename sheet.
    func beginInlineRename() -> Bool {
        guard editingEntry == nil else { return false }  // already editing
        let row = tableView.selectedRow
        guard row >= 0, let index = entryIndex(forRow: row) else { return false }
        let entry = entries[index]
        tableView.scrollRowToVisible(row)
        let nameCol = tableView.column(
            withIdentifier: NSUserInterfaceItemIdentifier(Column.name.rawValue))
        guard nameCol >= 0,
            let cell = tableView.view(atColumn: nameCol, row: row, makeIfNecessary: true)
                as? NSTableCellView,
            let field = cell.textField
        else { return false }
        editingEntry = entry
        editingRow = row
        renameCancelled = false
        field.stringValue = entry.name  // the plain name, without tag-dot / git decoration
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.textColor = .labelColor
        field.focusRingType = .default
        tableView.window?.makeFirstResponder(field)
        // Select the base name only (exclude the extension), the way Finder does.
        if let editor = field.currentEditor() {
            let ns = entry.name as NSString
            let ext = ns.pathExtension as NSString
            let baseLength =
                (!entry.isDirectory && ext.length > 0) ? ns.length - ext.length - 1 : ns.length
            editor.selectedRange = NSRange(location: 0, length: max(0, baseLength))
        }
        return true
    }

    /// Restore an edited name field to its plain-label appearance.
    private func endInlineEditing(_ field: NSTextField) {
        field.isEditable = false
        field.isSelectable = false
        field.isBordered = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.focusRingType = .none
    }

    /// Abandon an in-progress inline rename without committing. Called before a reload recycles the
    /// editing cell: otherwise a background folder change (FSEvents from another process) resigns
    /// the field and `controlTextDidEndEditing` would commit a half-typed name as a real rename.
    /// Clears the state first so that resignation is a no-op.
    func cancelInlineEdit() {
        guard editingEntry != nil else { return }
        let row = editingRow
        editingEntry = nil
        editingRow = -1
        renameCancelled = false
        defer { editEnded() }
        let nameCol = tableView.column(
            withIdentifier: NSUserInterfaceItemIdentifier(Column.name.rawValue))
        if nameCol >= 0, row >= 0, row < tableView.numberOfRows,
            let cell = tableView.view(atColumn: nameCol, row: row, makeIfNecessary: false)
                as? NSTableCellView,
            let field = cell.textField
        {
            endInlineEditing(field)
            if field.currentEditor() != nil { tableView.window?.makeFirstResponder(tableView) }
        }
    }

    // MARK: NSTextFieldDelegate (in-place rename)

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
        if selector == #selector(NSResponder.cancelOperation(_:)) {  // Esc abandons the edit
            renameCancelled = true
            tableView.window?.makeFirstResponder(tableView)
            return true
        }
        return false  // let Return / Tab end editing the usual way
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, let entry = editingEntry else { return }
        endInlineEditing(field)
        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let row = editingRow
        let cancelled = renameCancelled
        editingEntry = nil
        editingRow = -1
        renameCancelled = false
        defer { editEnded() }
        // Repaint the row so the stripped tag/git decoration returns, whether or not the name
        // changed; a successful rename also triggers a full re-list from the pane.
        if row >= 0, row < displayRows.count {
            tableView.reloadData(
                forRowIndexes: IndexSet(integer: row),
                columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
        }
        guard !cancelled, !newName.isEmpty, newName != entry.name else { return }
        onInlineRename?(entry, newName)
    }

    /// A plain single click: toggle a group header's collapsed state, or (in single-click-to-open
    /// mode) open the clicked row. Wired to the table's action unconditionally so header toggling
    /// always works, independent of the single-click-open preference.
    @objc private func handleSingleClick() {
        let row = tableView.clickedRow
        guard row >= 0, row < displayRows.count else { return }
        if case .header(let title) = displayRows[row] {
            toggleGroupCollapsed(title)
            return
        }
        guard singleClickToOpen else { return }
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.shift) || flags.contains(.command) { return }  // extending a selection
        guard let index = entryIndex(forRow: row) else { return }
        onOpen?(entries[index])
    }

    func setClickBehavior(singleClick: Bool, underlineHover: Bool) {
        singleClickToOpen = singleClick
        // The table's action stays wired (see setup) so header-collapse clicks always work; the
        // handler itself consults singleClickToOpen for the open-on-click behavior.
        if underlineHover != underlineOnHover {
            underlineOnHover = underlineHover
            if underlineHover {
                let area = NSTrackingArea(
                    rect: .zero,
                    options: [
                        .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect,
                    ],
                    owner: self, userInfo: nil)
                tableView.addTrackingArea(area)
                hoverTrackingArea = area
            } else {
                if let area = hoverTrackingArea { tableView.removeTrackingArea(area) }
                hoverTrackingArea = nil
                setHovered(-1)
            }
        }
    }

    @objc func mouseMoved(with event: NSEvent) {
        guard underlineOnHover else { return }
        setHovered(tableView.row(at: tableView.convert(event.locationInWindow, from: nil)))
    }

    @objc func mouseExited(with event: NSEvent) { setHovered(-1) }

    /// Move the hover highlight, reloading just the name cell of the old and new rows.
    private func setHovered(_ row: Int) {
        guard row != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = row
        let nameCol = tableView.column(
            withIdentifier: NSUserInterfaceItemIdentifier(Column.name.rawValue))
        guard nameCol >= 0 else { return }
        var rows = IndexSet()
        if old >= 0, old < displayRows.count { rows.insert(old) }
        if row >= 0, row < displayRows.count { rows.insert(row) }
        if !rows.isEmpty {
            tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: nameCol))
        }
    }

    // MARK: Open With

    private func selectedFileURLs() -> [URL] {
        return tableView.selectedRowIndexes.compactMap { row -> URL? in
            guard let index = entryIndex(forRow: row) else { return nil }
            let entry = entries[index]
            // Smart-result rows carry their real folder; normal rows use resolutionURL.
            if let location = entry.location {
                return URL(fileURLWithPath: location).appendingPathComponent(entry.name)
            }
            return resolutionURL?.appendingPathComponent(entry.name)
        }
    }

    func tableView(
        _ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]
    ) {
        guard !suppressSortCallback,
            let descriptor = tableView.sortDescriptors.first,
            let key = descriptor.key,
            let sortKey = ViewFormat.SortKey(rawValue: key)
        else { return }
        onSortChanged?(sortKey, descriptor.ascending)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        onSelectionChanged?()
    }

    /// Select and scroll to a row by name (no-op if not present).
    func select(name: String) {
        let rows = rows(forNames: [name])
        guard let row = rows.first else { return }
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    /// Scroll the current selection back into view (after a re-sort moved it) without changing it.
    func revealSelection() {
        guard let row = tableView.selectedRowIndexes.first else { return }
        tableView.scrollRowToVisible(row)
    }

    // UI-automation harness accessors (PATHEM_UI_TEST). Dead-stripped in release (only the DEBUG
    // harness calls them).
    func debugRowVisibleForName(_ name: String) -> Bool {
        guard let row = rows(forNames: [name]).first else { return false }
        return tableView.rows(in: tableView.visibleRect).contains(row)
    }
    func debugFireSort(_ key: ViewFormat.SortKey, ascending: Bool) {
        onSortChanged?(key, ascending)
    }
    var debugListClipHeight: CGFloat { scrollView.contentView.bounds.height }
    var debugListContentHeight: CGFloat { tableView.frame.height }

    /// Select all rows whose names are in the set (used to carry selection).
    func selectNames(_ names: Set<String>) {
        tableView.selectRowIndexes(rows(forNames: names), byExtendingSelection: false)
    }

    /// Reflect the active sort in the header: the sorted column shows an up/down
    /// triangle and is highlighted. Setting `sortDescriptors` alone does NOT draw the
    /// triangle (AppKit only does that in response to a live header click), so on load
    /// and after a menu-driven sort the indicator would be missing. Set the indicator
    /// image and highlighted column explicitly, and do it without re-firing onSortChanged.
    func showSortIndicator(key: ViewFormat.SortKey, ascending: Bool) {
        suppressSortCallback = true
        tableView.sortDescriptors = [NSSortDescriptor(key: key.rawValue, ascending: ascending)]
        suppressSortCallback = false
        let sorted = tableView.tableColumn(withIdentifier: .init(key.rawValue))
        // The system sort-indicator triangles (public named images, not exposed as Swift
        // static members): up for ascending, down for descending.
        let arrow = NSImage(
            named: ascending
                ? NSImage.Name("NSAscendingSortIndicator")
                : NSImage.Name("NSDescendingSortIndicator"))
        for column in tableView.tableColumns {
            tableView.setIndicatorImage(column === sorted ? arrow : nil, in: column)
        }
        tableView.highlightedTableColumn = sorted
    }

    /// The union of the selected rows' rects, clipped to the visible area, in window
    /// coordinates. Nil when nothing is selected or the selection is scrolled out of view.
    func selectionRectInWindow() -> NSRect? {
        let rows = tableView.selectedRowIndexes
        guard !rows.isEmpty else { return nil }
        var union = NSRect.null
        for row in rows { union = union.union(tableView.rect(ofRow: row)) }
        let visible = union.intersection(tableView.visibleRect)
        guard !visible.isNull, visible.height > 1 else { return nil }  // scrolled out of view
        return tableView.convert(visible, to: nil)
    }

    /// The real header state (which column is marked, its direction, and whether the
    /// triangle is actually drawn), for the layout smoke check.
    var debugSortIndicator: (column: String, ascending: Bool, drawn: Bool)? {
        guard let column = tableView.highlightedTableColumn else { return nil }
        return (
            column.identifier.rawValue, tableView.sortDescriptors.first?.ascending ?? true,
            tableView.indicatorImage(in: column) != nil
        )
    }

    // MARK: NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int { displayRows.count }

    /// Size the Name column so all columns exactly fill the visible width (Finder-style: Name grows
    /// and shrinks with the pane, value columns fixed). Runs on pane resize, so no column is ever
    /// clipped and no horizontal scrollbar is needed.
    /// Fit the visible columns into the pane without a horizontal scrollbar wherever
    /// possible: Name flexes first (down to its floor), then the value columns squeeze
    /// proportionally from their wanted widths toward their floors. Only when every
    /// column is floored does the table overflow and the scrollbar appear.
    @objc private func fitColumns() {
        guard
            let name = tableView.tableColumns.first(where: {
                $0.identifier.rawValue == Column.name.rawValue && !$0.isHidden
            })
        else { return }
        let others = tableView.tableColumns.filter { $0 !== name && !$0.isHidden }
        // Seed wanted widths lazily from each column's sensible default, NOT the current width:
        // AppKit's autosave may have restored a squeezed width from last quit, and seeding from
        // that would lock the column at its squeeze floor forever. User drags update wanted via
        // columnResized, so deliberate in-session sizing is still honored.
        // Date columns want the measured width of a full date (see seedWantedWidth), taken
        // again on each fit because the format, font size and language can each change it.
        for col in others { seedWantedWidth(col) }
        func wanted(_ col: NSTableColumn) -> CGFloat {
            wantedWidths[col.identifier.rawValue] ?? col.width
        }
        func floorOf(_ col: NSTableColumn) -> CGFloat {
            col.minWidth
        }
        // The table is wider than its columns: the .inset style pads the sides (32 pt) and
        // each gap adds intercell spacing. Compute that overhead analytically, and only
        // trust a live measurement when the table genuinely overflows the clip. Measuring
        // `frame - columns` unconditionally was a trap: when the columns are NARROWER than
        // the pane, AppKit stretches the table frame to the clip width, the blank space
        // reads as "chrome", and every column gets locked at its floor (the tiny-columns
        // bug in the right pane).
        let clipWidth = scrollView.contentView.bounds.width
        guard clipWidth > 60 else { return }  // mid-layout slivers would squeeze for nothing
        let visibleCount = others.count + 1
        let sumVisible = name.width + others.reduce(CGFloat(0)) { $0 + $1.width }
        if tableView.frame.width > clipWidth + 0.5 {
            measuredChrome = (max(0, tableView.frame.width - sumVisible), visibleCount)
        }
        // AppKit quantizes the column rectangles separately: an exact sum of
        // fractional widths can still overflow. Budget one point per column
        // for that rounding; genuinely too-narrow panes still hit their floors.
        let available = clipWidth - columnChrome(visibleCount: visibleCount) - CGFloat(visibleCount)
        let needsShrink = sumVisible > available
        func shouldResize(_ column: NSTableColumn, to width: CGFloat) -> Bool {
            abs(column.width - width) > 0.5 || (needsShrink && column.width > width)
        }
        let wantedOthers = others.reduce(CGFloat(0)) { $0 + wanted($1) }

        adjustingColumns = true
        defer { adjustingColumns = false }

        if available - wantedOthers >= name.minWidth {
            // Roomy: every value column at its wanted width, Name takes the rest.
            for col in others where shouldResize(col, to: wanted(col)) { col.width = wanted(col) }
            let target = available - wantedOthers
            if shouldResize(name, to: target) { name.width = target }
            return
        }
        // Tight: Name at its floor; squeeze the value columns toward their floors in
        // proportion to how much give each one has, so they land exactly on the pane
        // width until even the floors no longer fit.
        let sumFloors = others.reduce(CGFloat(0)) { $0 + floorOf($1) }
        let remaining = available - name.minWidth
        let give = wantedOthers - sumFloors
        let t = give > 0 ? max(0, min(1, (remaining - sumFloors) / give)) : 0
        for col in others {
            let target = floorOf(col) + (wanted(col) - floorOf(col)) * t
            if shouldResize(col, to: target) { col.width = target }
        }
        if shouldResize(name, to: name.minWidth) { name.width = name.minWidth }
    }

    /// The widths the user (or the defaults) asked for, keyed by column id; compression
    /// works from these, never overwriting intent with squeezed values.
    private var wantedWidths: [String: CGFloat] = [:]
    /// The table's horizontal chrome (side padding + intercell gaps) measured the last
    /// time the table truly overflowed the clip, with the visible column count it was
    /// measured at; nil until then (an analytic estimate covers the gap).
    private var measuredChrome: (width: CGFloat, columns: Int)?
    /// True while fitColumns itself is writing widths, so its own resize notifications
    /// aren't mistaken for user drags.
    private var adjustingColumns = false

    private func columnChrome(visibleCount: Int) -> CGFloat {
        let estimated = 32 + tableView.intercellSpacing.width * CGFloat(max(0, visibleCount - 1))
        guard let measuredChrome, measuredChrome.columns == visibleCount else { return estimated }
        // While resizing, the document frame can still reflect the previous column
        // layout. An undershoot leaves a sliver of real overflow and a legacy scroller.
        return max(estimated, measuredChrome.width)
    }

    /// PATHEM_SMOKE: how fully the visible columns (plus chrome) fill the clip after a
    /// fit. ~1.0 = exact fit, > 1 = genuine overflow (scrollbar), well under 1 = the
    /// tiny-columns regression.
    func debugColumnFillRatio() -> CGFloat {
        fitColumns()
        let visible = tableView.tableColumns.filter { !$0.isHidden }
        let sum = visible.reduce(CGFloat(0)) { $0 + $1.width }
        let overhead = columnChrome(visibleCount: visible.count)
        let clip = scrollView.contentView.bounds.width
        return clip > 0 ? (sum + overhead) / clip : 0
    }

    /// The Name column stays pinned at the left edge while the other columns scroll sideways.
    static let frozenNameColumnID = NSUserInterfaceItemIdentifier(Column.name.rawValue)
    /// The pinned column for this list's rows (the table and header carry their own copy).
    private var frozenColumnID: NSUserInterfaceItemIdentifier? = FileListController
        .frozenNameColumnID
    private var lastPinnedScrollX: CGFloat = 0
    #if DEBUG
    /// Planted-bug control for the native frozen-column check: switch the pin off everywhere.
    func debugUnpinFrozenColumn() {
        frozenColumnID = nil
        tableView.frozenColumnID = nil
        (tableView.headerView as? FrozenHeaderView)?.frozenColumnID = nil
        tableView.reloadData()
    }
    #endif

    @objc private func clipScrolled() {
        let x = scrollView.contentView.bounds.origin.x
        guard x != lastPinnedScrollX else { return }  // vertical scrolling needs no re-pin
        lastPinnedScrollX = x
        repinFrozenColumn()
    }

    /// Re-apply the pin to every live row and redraw the header (its pinned title moves too).
    func repinFrozenColumn() {
        let rows = tableView.rows(in: tableView.visibleRect)
        if rows.location != NSNotFound {
            for row in rows.location..<(rows.location + rows.length) {
                (tableView.rowView(atRow: row, makeIfNecessary: false) as? FrozenRowView)?
                    .applyPin()
            }
        }
        tableView.headerView?.needsDisplay = true
    }

    /// A user drag updates the column's wanted width and refits the rest around it.
    @objc private func columnResized(_ note: Notification) {
        guard !adjustingColumns,
            let col = note.userInfo?["NSTableColumn"] as? NSTableColumn,
            col.identifier.rawValue != Column.name.rawValue
        else { return }
        wantedWidths[col.identifier.rawValue] = col.width
        fitColumns()
    }

    // MARK: Drag and drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int)
        -> NSPasteboardWriting?
    {
        guard let index = entryIndex(forRow: row) else { return nil }  // headers don't drag
        let entry = entries[index]
        guard !entry.isDataless, let url = entryURL(entry) else { return nil }  // no location -> can't drag
        // A promise + file URL, so the drag lands in browsers/sandboxed apps and Finder alike.
        return FileDrag.item(for: url)
    }

    /// Where a drag that started in THIS list began (screen coords). NSTableView begins a drag after
    /// a tiny threshold, so a click with trackpad jitter starts one; dropping it on a neighbor then
    /// popped the "Move Here?" menu the user never asked for. We remember the start and ignore a drop
    /// that never traveled a real distance. nil unless this list is the drag source, so cross-pane
    /// and cross-app drops (which have no local start) are never gated.
    private var localDragStartScreen: NSPoint?
    private let intentionalDragDistance: CGFloat = 12  // below one row height; above jitter

    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession,
        endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        localDragStartScreen = nil
    }

    /// True when a drag that started in this list ended within a jitter's distance of where it began
    /// -- an accidental micro-drag (a click, essentially) that must not perform a move or pop a menu.
    private func isAccidentalMicroDrag(endingAtScreen drop: NSPoint) -> Bool {
        guard let start = localDragStartScreen else { return false }
        return hypot(drop.x - start.x, drop.y - start.y) < intentionalDragDistance
    }

    /// PATHEM_SMOKE: a near drop (jitter) counts as accidental; a far drop is intentional; a drop with
    /// no local start (cross-pane/app) is never gated. Guards the "click pops the Move Here menu" fix.
    func debugMicroDragIgnored() -> Bool {
        localDragStartScreen = NSPoint(x: 100, y: 100)
        let near = isAccidentalMicroDrag(endingAtScreen: NSPoint(x: 104, y: 103))  // ~5pt
        let far = isAccidentalMicroDrag(endingAtScreen: NSPoint(x: 100, y: 140))  // 40pt
        localDragStartScreen = nil
        let crossPane = isAccidentalMicroDrag(endingAtScreen: NSPoint(x: 104, y: 103))  // no source
        return near && !far && !crossPane
    }

    /// PATHEM_SMOKE: rows are draggable iff the pane's directory is known (each row resolves its
    /// URL against it). directoryURL is set synchronously by PaneController.reload, so this is true
    /// the instant the view exists -- a regression guard for the "rows show but nothing drags" bug.
    func debugRowsDraggable() -> Bool {
        guard
            let first = tableView.selectedRowIndexes.first
                ?? (numberOfRows(in: tableView) > 0 ? 0 : nil)
        else { return directoryURL != nil }  // no rows yet: fall back to the gate itself
        return tableView(tableView, pasteboardWriterForRow: first) != nil
    }

    /// Whether an inline rename is currently in progress (for the reload-safety smoke guard).
    var isInlineEditing: Bool { editingEntry != nil }
    var debugInlineEditActive: Bool { isInlineEditing }

    /// PATHEM_SMOKE: begin an in-place rename, then reload. A reload cancels the edit, which is why
    /// the pane must not reload while editing (the "New Folder created but no rename" bug: an FSEvents
    /// tick reloaded the list and cancelled the rename). True iff the edit began and the reload ended
    /// it. Host the scrollView in a window first (editing needs a realized cell).
    func debugReloadCancelsInlineEdit() -> Bool {
        directoryURL = URL(fileURLWithPath: "/tmp")
        let probe = [
            FileEntry(name: "probe.txt", isDirectory: false, size: 1, modificationDate: nil)
        ]
        setEntries(probe, preserveState: false)
        debugLayout(width: 500, height: 200)
        select(name: "probe.txt")
        let began = beginInlineRename()
        let editingAfterBegin = isInlineEditing
        setEntries(probe, preserveState: true)  // a watcher-style reload
        return began && editingAfterBegin && !isInlineEditing
    }

    /// PATHEM_SMOKE: an async cosmetic refresh (folder sizes, tags, git badges, extended columns)
    /// must NOT cancel an active inline rename by reloading. This was the "New Folder created but no
    /// rename" bug: a new folder's size refresh reloaded its row and resigned the editing field.
    /// True iff the edit begins and survives a cosmetic reload. Host the scrollView in a window first.
    func debugCosmeticReloadKeepsInlineEdit() -> Bool {
        directoryURL = URL(fileURLWithPath: "/tmp")
        let probe = [
            FileEntry(name: "probe.txt", isDirectory: false, size: 1, modificationDate: nil)
        ]
        setEntries(probe, preserveState: false)
        debugLayout(width: 500, height: 200)
        select(name: "probe.txt")
        guard beginInlineRename(), isInlineEditing else { return false }
        cosmeticReload(rows: IndexSet(integer: 0), columns: IndexSet(integer: 0))  // a size/tag/git refresh
        cosmeticReload()  // a full cosmetic reload (git/tags/extended columns)
        return isInlineEditing  // deferred while editing, so the edit survives
    }

    /// Whether the name cell at `row` exposes the clean filename to VoiceOver (A8 guard).
    func debugNameAXMatchesEntry(row: Int) -> Bool {
        guard let index = entryIndex(forRow: row) else { return false }
        let col = tableView.column(
            withIdentifier: NSUserInterfaceItemIdentifier(Column.name.rawValue))
        guard col >= 0,
            let cell = tableView.view(atColumn: col, row: row, makeIfNecessary: true)
                as? NSTableCellView
        else { return false }
        // The label now leads with the name and appends kind/size/date, so match on the prefix.
        return cell.textField?.accessibilityLabel()?.hasPrefix(entries[index].name) ?? false
    }

    /// The menu an empty-area right click returns (what `KeyTableView.menu(for:)` uses).
    func debugEmptySpaceMenu() -> NSMenu? { makeBackgroundMenu() ?? contextMenu.menu }

    /// Whether the empty-space (background) right-click menu for `dir` offers Empty Trash -- true
    /// only in the Trash. Guards the "Empty Trash on the Trash background, not just via a selection"
    /// behavior against regression.
    func debugBackgroundMenuHasEmptyTrash(forDir dir: URL) -> Bool {
        let saved = directoryURL
        directoryURL = dir
        defer { directoryURL = saved }
        guard let menu = makeBackgroundMenu() else { return false }
        contextMenu.menuNeedsUpdate(menu)  // apply the hide rules, as AppKit does on open
        return menu.items.contains {
            $0.representedObject as? String == "files.emptyTrash" && !$0.isHidden
        }
    }

    /// AX check on the first *entry* row, skipping any group-header rows (a grouped view puts a
    /// header at row 0, where entryIndex is nil). Returns nil when there are no entry rows, so the
    /// guard can skip rather than fail. Deterministic regardless of grouping.
    func debugFirstEntryNameAXMatches() -> Bool? {
        for row in 0..<numberOfRows(in: tableView) where entryIndex(forRow: row) != nil {
            return debugNameAXMatchesEntry(row: row)
        }
        return nil
    }

    func tableView(
        _ tableView: NSTableView, draggingSession session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet
    ) {
        localDragStartScreen = screenPoint  // to ignore an accidental micro-drag on drop (see acceptDrop)
        let urls = rowIndexes.compactMap { row -> URL? in
            guard let index = entryIndex(forRow: row), !entries[index].isDataless else {
                return nil
            }
            return entryURL(entries[index])
        }
        FileDrag.addLegacyFilenames(urls, to: session.draggingPasteboard)
    }

    /// The real file URL for an entry: its own `location` (smart/search results span folders)
    /// or the listed `directoryURL`. nil when neither is known.
    private func entryURL(_ entry: FileEntry) -> URL? {
        let path = PaneItemKey.path(for: entry, in: directoryURL)
        return path == entry.name ? nil : URL(fileURLWithPath: path)
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo,
        proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard let urls = draggedURLs(from: info), !urls.isEmpty else {
            springLoader.cancel()
            return []
        }
        // Over a folder row (that isn't one of the dragged items) -> drop INTO it, with
        // the row highlighted. Otherwise drop into the current folder.
        if let folder = folderRow(at: row, excluding: urls),
            !incomingURLs(urls, into: folder).isEmpty
        {
            tableView.setDropRow(row, dropOperation: .on)
            armSpring(atRow: row, folder: folder)  // dwell here to spring the folder open
        } else if NSApp.currentEvent?.modifierFlags.contains(.option) == true,
            fileRow(at: row, excluding: urls) != nil
        {
            // Dropping onto another file: highlight it: the drop offers a menu (group / archive /
            // replace) rather than the meaningless "into a file".
            springLoader.cancel()
            tableView.setDropRow(row, dropOperation: .on)
        } else {
            springLoader.cancel()
            guard !incomingURLs(urls, into: directoryURL).isEmpty else { return [] }
            tableView.setDropRow(-1, dropOperation: .on)  // into this folder
        }
        return resolvedDragOperation(for: info)
    }

    /// Spring-loaded folders: dwelling over a folder row during a drag opens it (via onOpen, which
    /// descends), so a drag can walk into a tree without dropping.
    private let springLoader = SpringLoader()
    private func armSpring(atRow row: Int, folder: URL) {
        guard let index = entryIndex(forRow: row) else {
            springLoader.cancel()
            return
        }
        let entry = entries[index]
        springLoader.arm(key: folder.path) { [weak self] in self?.onOpen?(entry) }
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
        row: Int, dropOperation: NSTableView.DropOperation
    ) -> Bool {
        springLoader.cancel()  // the drop resolved; don't spring afterward
        guard let urls = draggedURLs(from: info), !urls.isEmpty else { return false }
        guard !resolvedDragOperation(for: info).isEmpty else { return false }
        // A drag that began in this list but barely moved is a click with jitter, not a move. Ignore
        // it so a plain click near another file no longer pops the "Move Here / Copy Here" menu.
        if let window = tableView.window,
            isAccidentalMicroDrag(
                endingAtScreen: window.convertPoint(toScreen: info.draggingLocation))
        {
            return false
        }
        if let folder = folderRow(at: row, excluding: urls) {
            let incoming = incomingURLs(urls, into: folder)
            guard !incoming.isEmpty else { return false }
            onDropFiles?(incoming, resolvedDragOperation(for: info) == .move, folder)
            return true
        }
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true,
            let target = fileRow(at: row, excluding: urls)
        {
            onDropOntoFile?(urls, target)  // dropped onto a file -> the drop menu decides what to do
            return true
        }
        let incoming = incomingURLs(urls, into: directoryURL)
        guard !incoming.isEmpty else { return false }
        onDropFiles?(incoming, resolvedDragOperation(for: info) == .move, nil)
        return true
    }

    /// The file URL at `row`, if it's a non-directory not among the dragged items (the target of a
    /// file-onto-file drop).
    private func fileRow(at row: Int, excluding dragged: [URL]) -> URL? {
        guard let index = entryIndex(forRow: row), !entries[index].isDirectory,
            let dir = directoryURL
        else { return nil }
        let file = dir.appendingPathComponent(entries[index].name)
        let path = file.resolvingSymlinksInPath().standardizedFileURL.path
        if dragged.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == path }
        ) {
            return nil
        }
        return file
    }

    /// The folder URL at `row`, if it's a directory not among the dragged items.
    private func folderRow(at row: Int, excluding dragged: [URL]) -> URL? {
        guard let index = entryIndex(forRow: row), entries[index].isDirectory,
            let dir = directoryURL
        else { return nil }
        let folder = dir.appendingPathComponent(entries[index].name)
        let folderPath = folder.resolvingSymlinksInPath().standardizedFileURL.path
        // Don't allow dropping a folder onto itself.
        if dragged.contains(where: {
            $0.resolvingSymlinksInPath().standardizedFileURL.path == folderPath
        }) {
            return nil
        }
        return folder
    }

    /// All file URLs on the drag pasteboard.
    private func draggedURLs(from info: NSDraggingInfo) -> [URL]? {
        FileDrag.readFileURLs(from: info.draggingPasteboard)
    }

    /// Of `urls`, the ones not already directly inside `destination` (dropping onto their
    /// own folder is a no-op). Symlink-resolved + case-insensitive.
    private func incomingURLs(_ urls: [URL], into destination: URL?) -> [URL] {
        guard let destination else { return [] }
        let destPath = destination.resolvingSymlinksInPath().standardizedFileURL.path
        return urls.filter {
            let parent = $0.deletingLastPathComponent().resolvingSymlinksInPath()
                .standardizedFileURL.path
            return parent.compare(destPath, options: .caseInsensitive) != .orderedSame
        }
    }

    /// When dragging items between folders moves by default (Settings > General);
    /// Command then copies. When off it copies and Command
    /// moves.
    var dragMovesByDefault = Preferences.default.dragMovesByDefault

    /// Resolve copy vs move from the default and the Command modifier (which inverts
    /// it). Move only when the source actually offers it (e.g. same volume).
    private func resolvedDragOperation(for info: NSDraggingInfo) -> NSDragOperation {
        FileDrag.operation(for: info, movesByDefault: dragMovesByDefault)
    }

    // MARK: NSTableViewDelegate

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
    {
        // Group-header rows span the width; render the header once (nil column or the name
        // column) and nothing for the other columns.
        if row < displayRows.count, case .header(let title) = displayRows[row] {
            let isNameOrSpanning =
                tableColumn == nil || tableColumn?.identifier.rawValue == Column.name.rawValue
            return isNameOrSpanning ? groupHeaderView(title) : nil
        }
        guard let tableColumn, let entryIndex = entryIndex(forRow: row) else { return nil }
        cellRequests += 1

        let id = tableColumn.identifier
        let isName = id.rawValue == Column.name.rawValue
        let cell =
            (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView)
            ?? Self.makeCell(id, withIcon: isName)

        let entry = entries[entryIndex]
        cell.textField?.font = .systemFont(ofSize: listFontSize)
        // Dim items marked for cut, then hidden (dotfile) items -- so when "show hidden
        // files" is on you can tell the hidden ones apart from ordinary files, as Finder does.
        cell.alphaValue = isCut(entry) ? 0.45 : (entry.isHidden ? 0.5 : 1.0)
        switch Column(rawValue: id.rawValue) {
        case .name:
            cell.textField?.delegate = self  // so in-place rename commits reach us
            // A matching color rule tints/styles the name; else the dataless/normal default.
            let ruleStyle = FileColorStyle.style(
                for: entry, rules: colorRules, baseFont: .systemFont(ofSize: listFontSize))
            cell.textField?.font = ruleStyle?.font ?? .systemFont(ofSize: listFontSize)
            let defaultColor: NSColor = entry.isDataless ? .secondaryLabelColor : .labelColor
            cell.textField?.textColor = ruleStyle?.color ?? defaultColor
            let baseIcon: NSImage
            if entry.isDataless {
                baseIcon = Self.cloudIcon
            } else if allowsLocalMetadata {
                baseIcon = FileIconCache.icon(for: entry, in: directoryURL)
            } else {
                // FileIconCache intentionally reads each package's own icon.
                // A remote .app/.bundle path is not a host package: use only
                // the generic type icon, without resolving its location.
                let type: UTType =
                    entry.isDirectory
                    ? .folder
                    : (UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data)
                baseIcon = NSWorkspace.shared.icon(for: type)
            }
            cell.imageView?.image =
                allowsLocalMetadata
                ? CloudBadge.decorate(baseIcon, for: entry, in: directoryURL) : baseIcon
            let iconSize = CGFloat(deliveredViewOptions?.listIconSize ?? 16)
            for constraint in cell.imageView?.constraints ?? []
            where constraint.firstAttribute == .width || constraint.firstAttribute == .height {
                constraint.constant = iconSize
            }
            let identity = ObjectIdentifier(cell)
            previewFiles[identity] = nil
            let previewKind = IconSetManager.shared.previewKind(for: entry)
            if allowsLocalMetadata, deliveredViewOptions?.showIconPreviews == true,
                !entry.isDirectory,
                !entry.isDataless,
                previewKind != .none,
                let base = entry.location.map({ URL(fileURLWithPath: $0) }) ?? directoryURL
            {
                let url = base.appendingPathComponent(entry.name)
                previewFiles[identity] = url.path
                let generation = localMetadataGeneration
                #if DEBUG
                debugPreviewRequestCount += 1
                #endif
                ThumbnailProvider.shared.generate(
                    url, size: .init(width: iconSize, height: iconSize),
                    scale: cell.window?.backingScaleFactor ?? 2, kind: previewKind
                ) { [weak self, weak cell] image in
                    guard let self, let cell, self.allowsLocalMetadata,
                        self.localMetadataGeneration == generation,
                        self.previewFiles[identity] == url.path
                    else {
                        return
                    }
                    cell.imageView?.image = CloudBadge.decorate(
                        image, for: entry, in: self.directoryURL)
                }
            }
            let colors = tagColors(for: entry)
            let git = gitState(for: entry)
            if colors.isEmpty, git == nil {
                cell.textField?.stringValue = entry.name
            } else {
                cell.textField?.attributedStringValue = FileNameDecoration.decoratedName(
                    entry.name, git: git, dots: colors, size: listFontSize,
                    nameFont: ruleStyle?.font, nameColor: ruleStyle?.color)
            }
            // VoiceOver otherwise reads the git letter + tag-dot glyphs in the attributed name; give
            // it a clean spoken description instead: name, kind, size, and modified date, so a
            // screen-reader user hears more than the bare filename the cell shows.
            cell.textField?.setAccessibilityLabel(FileAXLabel.describe(entry))
            if underlineOnHover, row == hoveredRow, let field = cell.textField {
                let text =
                    field.attributedStringValue.length > 0
                    ? NSMutableAttributedString(attributedString: field.attributedStringValue)
                    : NSMutableAttributedString(
                        string: field.stringValue,
                        attributes: [
                            .font: NSFont.systemFont(ofSize: listFontSize),
                            .foregroundColor: field.textColor ?? NSColor.labelColor,
                        ])
                text.addAttribute(
                    .underlineStyle, value: NSUnderlineStyle.single.rawValue,
                    range: NSRange(location: 0, length: text.length))
                field.attributedStringValue = text
            }
        case .size:
            if entry.isDirectory {
                if let measure = folderSize(for: entry) {
                    // A trailing "+" marks an undercount from an unreadable subtree.
                    cell.textField?.stringValue =
                        byteFormatter.string(fromByteCount: measure.bytes)
                        + (measure.complete ? "" : "+")
                    cell.toolTip = nil
                } else if let reason = folderSizeSkipReason(for: entry) {
                    // Deliberately not sized: say so, instead of a "--" that looks unfinished.
                    cell.textField?.stringValue = "—"
                    cell.toolTip = FolderSizeSkipSettings.explanation(reason)
                } else {
                    cell.textField?.stringValue = "--"
                    cell.toolTip = nil
                }
            } else {
                cell.textField?.stringValue = byteFormatter.string(fromByteCount: entry.size)
                cell.toolTip = nil
            }
        case .kind:
            cell.textField?.stringValue = entry.viewMetadata?.kind ?? FileAXLabel.kind(for: entry)
        case .date:
            cell.textField?.stringValue =
                entry.modificationDate.map { dateFormatter.string(from: $0) } ?? ""
        case .dateCreated:
            cell.textField?.stringValue =
                entry.creationDate.map { dateFormatter.string(from: $0) } ?? ""
        case .dateAccessed:
            cell.textField?.stringValue =
                (entry.viewMetadata?.lastOpenedDate ?? extendedValue(for: entry)?.lastOpenedDate)
                .map { dateFormatter.string(from: $0) } ?? ""
        case .ext:
            cell.textField?.stringValue =
                entry.isDirectory ? "" : (entry.name as NSString).pathExtension.lowercased()
        case .git:
            cell.textField?.stringValue =
                gitState(for: entry).map { FileNameDecoration.gitBadge($0).letter } ?? ""
        case .path:
            cell.textField?.stringValue = entry.location ?? directoryURL?.path ?? ""
            cell.textField?.textColor = .secondaryLabelColor
        case .dimensions, .permissions, .owner, .whereFrom, .comment:
            let info = extendedValue(for: entry)
            let value: String?
            switch Column(rawValue: id.rawValue) {
            case .dimensions:
                value = entry.viewMetadata?.media?.dimensionsLabel ?? info?.dimensions
            case .permissions: value = info?.permissions
            case .owner: value = info?.owner
            case .whereFrom: value = info?.whereFrom
            case .comment: value = info?.comment
            default: value = nil
            }
            cell.textField?.stringValue = value ?? ""
            cell.textField?.textColor = .secondaryLabelColor
        case .dateTaken, .camera, .duration, .artist, .album, .pages, .codec, .bitRate:
            let media = entry.viewMetadata?.media ?? extendedValue(for: entry)?.media
            let text: String?
            switch Column(rawValue: id.rawValue) {
            case .dateTaken: text = media?.dateTaken.map { dateFormatter.string(from: $0) }
            case .camera: text = media?.camera
            case .duration: text = media?.duration.map { MediaColumns.durationLabel($0) }
            case .artist: text = media?.artist
            case .album: text = media?.album
            case .pages: text = media?.pages.map(String.init)
            case .codec: text = media?.codec
            case .bitRate: text = media?.bitRate.flatMap { MediaColumns.bitRateLabel($0) }
            default: text = nil
            }
            cell.textField?.stringValue = text ?? ""
            cell.textField?.textColor = .secondaryLabelColor
            cell.toolTip = L(
                "columns.metadataHint",
                "Blank when the file or its provider does not supply this metadata.")
        case .dateAdded, .tags, .cloudStatus, .sharedBy, .modifiedBy, .version:
            let info = extendedValue(for: entry)
            switch Column(rawValue: id.rawValue) {
            case .dateAdded:
                cell.textField?.stringValue =
                    (entry.viewMetadata?.dateAdded ?? info?.dateAdded).map {
                        dateFormatter.string(from: $0)
                    } ?? ""
            case .tags:
                cell.textField?.stringValue =
                    info?.tags ?? entry.viewMetadata.map { $0.tagNames.joined(separator: ", ") }
                    ?? ""
            case .sharedBy: cell.textField?.stringValue = info?.sharedBy ?? ""
            case .modifiedBy: cell.textField?.stringValue = info?.modifiedBy ?? ""
            case .version: cell.textField?.stringValue = info?.version ?? ""
            case .cloudStatus:
                switch info?.cloudStatus {
                case "error": cell.textField?.stringValue = L("cloud.error", "Sync error")
                case "downloading":
                    cell.textField?.stringValue = L("cloud.downloading", "Downloading")
                case "uploading": cell.textField?.stringValue = L("cloud.uploading", "Uploading")
                case "online": cell.textField?.stringValue = L("cloud.online", "In iCloud")
                case "pending":
                    cell.textField?.stringValue = L("cloud.pending", "Waiting to upload")
                case "downloaded": cell.textField?.stringValue = L("cloud.downloaded", "Downloaded")
                default: cell.textField?.stringValue = ""
                }
            default: break
            }
            cell.toolTip = L(
                "columns.metadataHint",
                "Blank when the file or its provider does not supply this metadata.")
        case .none:
            if id.rawValue.hasPrefix("extras.") {
                let handler = String(id.rawValue.dropFirst("extras.".count))
                cell.textField?.stringValue = extrasColumns.value(
                    handler: handler, name: entry.name)
                cell.toolTip = cell.textField?.stringValue
            }
        }
        return cell
    }

    // MARK: Group rows (Arrange By)

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if row < displayRows.count, case .header = displayRows[row] { return true }
        return false
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        entryIndex(forRow: row) != nil  // headers are not selectable
    }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if row < displayRows.count, case .header = displayRows[row] { return 20 }
        return tableView.rowHeight
    }

    /// A section-header cell for a group row: a small, semibold, uppercase-ish label.
    private func groupHeaderView(_ title: String) -> NSView {
        let id = NSUserInterfaceItemIdentifier("groupHeader")
        let cell =
            (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView)
            ?? {
                let view = NSTableCellView()
                view.identifier = id
                let field = NSTextField(labelWithString: "")
                field.font = .systemFont(ofSize: 11, weight: .semibold)
                field.textColor = .secondaryLabelColor
                field.lineBreakMode = .byTruncatingTail
                field.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(field)
                view.textField = field
                NSLayoutConstraint.activate([
                    field.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
                    field.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
                    field.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                ])
                return view
            }()
        let collapsed = collapsedGroups.contains(title)
        let count = groupCounts[title] ?? 0
        cell.textField?.stringValue = "\(collapsed ? "▸" : "▾")  \(title)  (\(count))"
        return cell
    }

    /// Tint a tagged row with its (first) label color, so labels read as colored
    /// rows, not just dots.
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("tintRow")
        let rowView =
            (tableView.makeView(withIdentifier: id, owner: self) as? TintRowView)
            ?? {
                let view = TintRowView()
                view.identifier = id
                return view
            }()
        let color = entryIndex(forRow: row).flatMap { tagColors(for: entries[$0]).first }
        rowView.frozenColumnID = frozenColumnID
        rowView.tint = color.map { TagColors.nsColor($0) }
        rowView.themedFill = themedRowFill(row)
        return rowView
    }

    /// Under a tinted theme with no folder background, the row's own fill: the theme background,
    /// with the theme's stripe on odd rows when alternating rows are on. Nil otherwise, so the
    /// row view draws as AppKit would.
    private func themedRowFill(_ row: Int) -> NSColor? {
        guard let stripe = ThemeManager.shared.stripeColor, backgroundColor == nil else {
            return nil
        }
        return configuredAlternating && row % 2 == 1
            ? stripe : ThemeManager.shared.contentBackground
    }

    /// A human-readable file kind (localized) derived from the type, no I/O.
    /// The right-click menu on the column header: toggle each optional column.
    private func makeHeaderMenu() -> NSMenu {
        let menu = NSMenu()
        for column in Column.allCases where column != .name {  // Name is always shown
            let item = NSMenuItem(
                title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column.rawValue
            menu.addItem(item)
        }
        for column in tableView.tableColumns where column.identifier.rawValue.hasPrefix("extras.") {
            let item = NSMenuItem(
                title: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = column.identifier.rawValue
            menu.addItem(item)
        }
        return menu
    }

    @objc private func toggleColumn(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
            let column = tableView.tableColumn(withIdentifier: .init(id))
        else { return }
        column.isHidden.toggle()
        // Showing a metadata column needs its values computed; hiding one lets the pass stop.
        if Column(rawValue: id)?.isExtended == true || id.hasPrefix("extras.") {
            refreshExtendedColumnsAsync()
        }
        rememberColumns()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // Check the header-menu items that map to a column's visibility.
        if let id = menuItem.representedObject as? String,
            let column = tableView.tableColumn(withIdentifier: .init(id))
        {
            menuItem.state = column.isHidden ? .off : .on
        }
        return true
    }

    private static func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool)
        -> NSTableCellView
    {
        let cell = NSTableCellView()
        cell.identifier = id
        // The Name column reads as a label but can be flipped to an editable field for in-place
        // rename (see beginInlineRename); other columns stay plain labels.
        let field: NSTextField
        if withIcon {
            field = NSTextField()
            field.isEditable = false
            field.isSelectable = false
            field.isBordered = false
            field.isBezeled = false
            field.drawsBackground = false
            field.backgroundColor = .clear
            field.focusRingType = .none
        } else {
            field = NSTextField(labelWithString: "")
        }
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 13)
        cell.addSubview(field)
        cell.textField = field

        if withIcon {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.imageScaling = .scaleProportionallyUpOrDown
            cell.addSubview(icon)
            cell.imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        } else {
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        return cell
    }

    /// Tag colors for a row. The cell path never does a syscall on the main thread: a
    /// hit returns the cached value; a miss schedules a background read for the rows
    /// the table actually asks about (the visible window) and returns [] for now, so a
    /// later redraw shows the dots. A cached empty array means "read, no tags" and is
    /// distinct from a miss, so it never re-enqueues.
    private func tagColors(for entry: FileEntry) -> [FileTag.Color] {
        guard allowsLocalMetadata, directoryURL != nil else { return [] }  // search results span folders: no dots
        let key = cacheKey(for: entry)
        if let cached = tagCache[key] { return cached }
        // Tag grouping needs every tag up front to build its buckets and reads them
        // eagerly in refreshTagsAsync, so it must not also enqueue the whole listing here.
        if groupKey != .tag { scheduleTagRead(key) }
        return []
    }

    /// Queue a tag read for `key`, coalescing every miss during one cell-layout pass
    /// into a single background batch on the next runloop turn.
    private func scheduleTagRead(_ key: String) {
        guard allowsLocalMetadata else { return }
        pendingTagReads.insert(key)
        guard !tagReadScheduled else { return }
        tagReadScheduled = true
        DispatchQueue.main.async { [weak self] in self?.flushTagReads() }
    }

    private func flushTagReads() {
        tagReadScheduled = false
        let keys = pendingTagReads
        pendingTagReads.removeAll()
        guard allowsLocalMetadata, !keys.isEmpty else { return }
        let generation = tagReadGeneration  // captured; only navigation/invalidation bumps it
        let localGeneration = localMetadataGeneration
        let localGen = localMetadataGen
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var result: [String: [FileTag.Color]] = [:]
            result.reserveCapacity(keys.count)
            for key in keys {
                guard localGen.isCurrent(localGeneration) else { return }
                result[key] = FileTags.tags(of: URL(fileURLWithPath: key)).map(\.color).filter {
                    $0 != .none
                }
            }
            DispatchQueue.main.async {
                guard let self, self.allowsLocalMetadata,
                    self.tagReadGeneration == generation,
                    self.localMetadataGeneration == localGeneration
                else { return }  // folder/provider changed: drop
                for (key, colors) in result { self.tagCache[key] = colors }  // cache empties too, so no re-enqueue
                // Redraw the visible rows only when a dot actually appeared, so the
                // common untagged folder never triggers a second reload.
                if result.contains(where: { !$0.value.isEmpty }) { self.reloadVisibleRowsForTags() }
            }
        }
    }

    private func reloadVisibleRowsForTags() {
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0, tableView.numberOfColumns > 0 else { return }
        tableView.reloadData(
            forRowIndexes: IndexSet(
                integersIn: visible.location..<(visible.location + visible.length)),
            columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
    }

    /// Drop all cached/pending tag state and invalidate any in-flight read (a new
    /// folder, or the app changed tags). The next cell layout lazily re-reads what's visible.
    private func clearTagState() {
        tagCache.removeAll()
        pendingTagReads.removeAll()
        tagReadGeneration += 1
    }

    /// Update the git overlays and redraw if anything changed.
    func setGitStates(_ states: [String: GitFileState]) {
        guard states != gitStates else { return }
        let hadAny = !gitStates.isEmpty
        gitStates = states
        if hadAny || !states.isEmpty { cosmeticReload() }
    }

    private func gitState(for entry: FileEntry) -> GitFileState? {
        guard !gitStates.isEmpty else { return nil }
        return gitStates[cacheKey(for: entry)]
    }

    /// Drop cached tag colors so the next refresh re-reads from disk (call after
    /// the app itself changes tags). The next cell layout lazily re-reads what's visible.
    func invalidateTagCache() { clearTagState() }

    /// Paths currently marked for cut, dimmed until pasted or the cut is cleared.
    private var cutPaths: Set<String> = []

    func setCutPaths(_ paths: Set<String>) {
        guard paths != cutPaths else { return }
        let changed = paths.symmetricDifference(cutPaths)  // only these rows change appearance
        cutPaths = paths
        var rows = IndexSet()
        for (index, entry) in entries.enumerated() where changed.contains(cacheKey(for: entry)) {
            if let row = row(forEntryIndex: index) { rows.insert(row) }  // entry index -> table row
        }
        guard !rows.isEmpty else { return }  // the cut/clear was in another folder
        tableView.reloadData(
            forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
    }

    /// The on-disk path of an entry (smart-result rows carry their own folder;
    /// normal rows live in directoryURL).
    /// The absolute on-disk path of a row, used as the key for the tag, size, and
    /// cut caches. Built with `NSString` (cheap) rather than `URL.appendingPathComponent`
    /// so it can run per cell in the scroll hot path; smart-result rows carry their
    /// own folder, normal rows live in `directoryPath`. All cache writers build keys
    /// the same way (see `Self.key`) so lookups always hit.
    private func cacheKey(for entry: FileEntry) -> String {
        Self.key(base: entry.location ?? directoryPath, name: entry.name)
    }

    // Pure string join, so it is safe to call from the background folder-size work (nonisolated
    // keeps it callable off the main actor under the CI toolchain's stricter isolation checking).
    nonisolated private static func key(base: String?, name: String) -> String {
        guard let base else { return name }
        return (base as NSString).appendingPathComponent(name)
    }

    private func isCut(_ entry: FileEntry) -> Bool {
        guard !cutPaths.isEmpty else { return false }
        return cutPaths.contains(cacheKey(for: entry))
    }

    /// A cached folder size, or nil when not computed (or the option is off).
    private func folderSize(for entry: FileEntry) -> DirectorySize.Measurement? {
        guard allowsLocalMetadata, calculateFolderSizes, entry.isDirectory, directoryURL != nil
        else { return nil }
        return folderSizeCache[cacheKey(for: entry)]
    }

    /// Why this folder is left out of the automatic size walk (nil when it is sized, when the
    /// option is off, or once the user asked for this folder's size).
    private func folderSizeSkipReason(for entry: FileEntry) -> FolderSizeSkip.Reason? {
        guard allowsLocalMetadata, calculateFolderSizes, entry.isDirectory, directoryURL != nil
        else { return nil }
        let path = cacheKey(for: entry)
        return forcedSizePaths.contains(path) ? nil : FolderSizeSkipSettings.reason(for: path)
    }

    /// Whether "Calculate Size" would do anything for the current selection.
    var canCalculateSelectedFolderSizes: Bool {
        selectedEntries.contains { folderSizeSkipReason(for: $0) != nil }
    }

    /// Size the selected skipped folders now, at the user's request.
    func calculateSelectedFolderSizes() {
        let wanted = selectedEntries.filter { folderSizeSkipReason(for: $0) != nil }
        guard !wanted.isEmpty else { return }
        for entry in wanted { forcedSizePaths.insert(cacheKey(for: entry)) }
        tableView.reloadData()
        refreshFolderSizesAsync()
    }

    @objc private func folderSizeSkipSettingsChanged() {
        guard calculateFolderSizes else { return }
        tableView.reloadData()
        refreshFolderSizesAsync()
    }

    #if DEBUG
    /// List `entries` for `dir` with folder sizes on, at a real geometry, for the smoke test.
    func debugLoadWithFolderSizes(_ entries: [FileEntry], in dir: URL) {
        directoryURL = dir
        setEntries(entries, preserveState: false)
        debugLayout(width: 600, height: 300)
        setCalculateFolderSizes(true)
    }
    /// Whether the right-click menu, updated for the current selection as AppKit would before
    /// showing it, offers Calculate Size (nil when the item is not in the menu at all).
    func debugContextMenuOffersCalculateSize() -> Bool? {
        contextMenu.menuNeedsUpdate(contextMenu.menu)
        guard
            let item = contextMenu.menu.items.first(where: {
                ($0.representedObject as? String) == "files.calculateSize"
            })
        else { return nil }
        return !item.isHidden
    }
    func debugSelect(named name: String) {
        guard let index = entries.firstIndex(where: { $0.name == name }),
            let row = row(forEntryIndex: index)
        else { return }
        tableView.selectRowIndexes([row], byExtendingSelection: false)
    }
    /// The size column's text and tooltip for a folder row, for the smoke test.
    func debugSizeCell(named name: String) -> (text: String, tip: String?)? {
        guard let index = entries.firstIndex(where: { $0.name == name }),
            let row = row(forEntryIndex: index)
        else { return nil }
        let column = tableView.column(withIdentifier: .init(Column.size.rawValue))
        guard column >= 0,
            let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: true)
                as? NSTableCellView
        else { return nil }
        return (cell.textField?.stringValue ?? "", cell.toolTip)
    }
    #endif

    /// Turn the "calculate all sizes" option on or off.
    func setCalculateFolderSizes(_ on: Bool) {
        guard on != calculateFolderSizes else { return }
        calculateFolderSizes = on
        if on {
            tableView.reloadData()  // skipped folders show their dash and reason at once
            refreshFolderSizesAsync()
        } else {
            _ = sizeGen.bump()  // cancel any in-flight computation
            tableView.reloadData()  // folders go back to "--"
        }
    }

    /// Compute folder sizes off the main thread, publishing each row as it finishes
    /// (reusing already-computed sizes). The walk stops early once its generation is
    /// stale (a newer listing or the option turned off), and each publish is O(1).
    private func refreshFolderSizesAsync() {
        guard allowsLocalMetadata, calculateFolderSizes, let dir = directoryURL else { return }
        let generation = sizeGen.bump()
        let folders: [(name: String, row: Int)] = entries.enumerated()
            .compactMap { row, entry in entry.isDirectory ? (entry.name, row) : nil }
        let known = folderSizeCache
        let gen = sizeGen
        let base = dir.path
        // Caches, temporary folders and build output are not walked unless asked for; a size
        // already on record for one is still shown, since that costs nothing.
        let skipped = Set(
            entries.filter { folderSizeSkipReason(for: $0) != nil }.map { cacheKey(for: $0) })
        let sizeColumn = tableView.column(withIdentifier: .init(Column.size.rawValue))
        // Each folder's subtree walk is independent, so compute several at once instead
        // of one-at-a-time. Workers stride through the list (interleaved) and each keeps
        // its own batch, publishing on the main thread as sizes finish, so they fill in
        // progressively and a folder full of large subfolders is much faster.
        let workers = min(6, max(2, ProcessInfo.processInfo.activeProcessorCount - 1))
        for offset in 0..<workers {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var batch:
                    [(path: String, name: String, row: Int, size: DirectorySize.Measurement)] = []
                func flush() {
                    let pending = batch
                    batch = []
                    DispatchQueue.main.async { [weak self] in
                        self?.publishFolderSizes(
                            pending, generation: generation, sizeColumn: sizeColumn)
                    }
                }
                var index = offset
                while index < folders.count {
                    guard gen.isCurrent(generation) else { return }  // navigated away / disabled
                    let folder = folders[index]
                    let path = Self.key(base: base, name: folder.name)  // same key as viewFor
                    let size: DirectorySize.Measurement
                    switch Self.resolveFolderSize(
                        path: path, known: known, skipped: skipped,
                        isCancelled: { !gen.isCurrent(generation) })
                    {
                    case .size(let resolved): size = resolved
                    case .skipped:
                        index += workers
                        continue
                    case .cancelled: return
                    }
                    batch.append((path, folder.name, folder.row, size))
                    if batch.count >= 16 { flush() }
                    index += workers
                }
                if !batch.isEmpty { flush() }
            }
        }
    }

    private enum FolderSizeOutcome {
        case size(DirectorySize.Measurement)
        case skipped, cancelled
    }

    /// One folder's size for the list: this session's value, else the stored value while the
    /// folder's mtime is unchanged (a single stat instead of a recursive walk), else a walk.
    /// A skipped folder (cache, temporary, build output) is never walked here, but a size
    /// already on record for it is still returned, since that costs nothing. The walk stops
    /// part-way, not only between folders, once `isCancelled` turns true.
    nonisolated private static func resolveFolderSize(
        path: String, known: [String: DirectorySize.Measurement], skipped: Set<String>,
        isCancelled: @escaping @Sendable () -> Bool
    ) -> FolderSizeOutcome {
        if let inSession = known[path] { return .size(inSession) }
        let url = URL(fileURLWithPath: path)
        let mtime = FolderSizeStore.mtimeKey(of: url)
        if let cached = FolderSizeStore.shared.measurement(forPath: path, mtime: mtime) {
            return .size(cached)
        }
        if skipped.contains(path) { return .skipped }
        guard let walked = DirectorySize.total(of: url, isCancelled: isCancelled) else {
            return .cancelled
        }
        FolderSizeStore.shared.record(path: path, measurement: walked, mtime: mtime)
        return .size(walked)
    }

    #if DEBUG
    /// The smoke test runs inside a main-queue block, where the background walk's results
    /// cannot be delivered. This resolves every folder with the same per-folder rule and
    /// publishes through the same path, synchronously.
    func debugResolveFolderSizesNow() {
        guard calculateFolderSizes else { return }
        let generation = sizeGen.bump()
        let skipped = Set(
            entries.filter { folderSizeSkipReason(for: $0) != nil }.map { cacheKey(for: $0) })
        var done: [(path: String, name: String, row: Int, size: DirectorySize.Measurement)] = []
        for (row, entry) in entries.enumerated() where entry.isDirectory {
            let path = cacheKey(for: entry)
            if case .size(let size) = Self.resolveFolderSize(
                path: path, known: folderSizeCache, skipped: skipped, isCancelled: { false })
            {
                done.append((path, entry.name, row, size))
            }
        }
        publishFolderSizes(
            done, generation: generation,
            sizeColumn: tableView.column(withIdentifier: .init(Column.size.rawValue)))
    }
    #endif

    /// Apply a batch of computed folder sizes and redraw just those rows' size cells.
    private func publishFolderSizes(
        _ pending: [(path: String, name: String, row: Int, size: DirectorySize.Measurement)],
        generation: Int, sizeColumn: Int
    ) {
        guard sizeGen.isCurrent(generation) else { return }
        var rows = IndexSet()
        for item in pending
        where item.row < entries.count && entries[item.row].isDirectory
            && entries[item.row].name == item.name
        {
            folderSizeCache[item.path] = item.size
            if let tableRow = row(forEntryIndex: item.row) { rows.insert(tableRow) }  // entry index -> table row
        }
        guard !rows.isEmpty else { return }
        let columns =
            sizeColumn >= 0
            ? IndexSet(integer: sizeColumn) : IndexSet(integersIn: 0..<tableView.numberOfColumns)
        cosmeticReload(rows: rows, columns: columns)
    }

    /// After a listing change: tag grouping needs every tag up front to build its
    /// buckets, so read them all here. Every other layout reads tags lazily for the
    /// visible rows (see tagColors), so there is nothing eager to do. Generation-guarded
    /// so a later listing supersedes an in-flight read.
    private func refreshTagsAsync() {
        guard allowsLocalMetadata, let dir = directoryURL else {
            clearTagState()
            return
        }
        guard groupKey == .tag else { return }  // the lazy visible-window path handles every other case
        tagReadGeneration += 1
        let generation = tagReadGeneration
        let base = dir.path
        let names = entries.map(\.name)
        let known = tagCache
        let localGeneration = localMetadataGeneration
        let localGen = localMetadataGen
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var result: [String: [FileTag.Color]] = [:]
            result.reserveCapacity(names.count)
            for name in names {
                guard localGen.isCurrent(localGeneration) else { return }
                let path = Self.key(base: base, name: name)  // same key construction as viewFor's lookups
                if let cached = known[path] {
                    result[path] = cached
                } else {
                    result[path] = FileTags.tags(of: URL(fileURLWithPath: path)).map(\.color)
                        .filter { $0 != .none }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.allowsLocalMetadata,
                    self.tagReadGeneration == generation,
                    self.localMetadataGeneration == localGeneration
                else { return }
                self.tagCache = result
                // Don't rebuild/reload while an inline rename is open (it recycles the editing cell
                // and ends the edit); catch up in editEnded, which also rebuilds the tag buckets.
                guard self.editingEntry == nil else {
                    self.deferredCosmeticReload = true
                    return
                }
                // The buckets depend on the tags we just read, so rebuild the display rows
                // (preserving selection) and reload.
                let selected = Set(self.selectedEntries.map(\.name))
                self.rebuildDisplayRows()
                self.tableView.reloadData()
                self.tableView.selectRowIndexes(
                    self.rows(forNames: selected), byExtendingSelection: false)
            }
        }
    }

    /// Which metadata columns are currently visible (so the pass only does needed work).
    private func visibleExtendedRequest() -> FileColumns.Request {
        guard allowsLocalMetadata else { return [] }
        var request: FileColumns.Request = []
        func on(_ column: Column, _ flag: FileColumns.Request) {
            if let col = tableView.tableColumn(withIdentifier: .init(column.rawValue)),
                !col.isHidden
            {
                request.insert(flag)
            }
        }
        on(.permissions, .permissions)
        on(.owner, .owner)
        on(.whereFrom, .whereFrom)
        on(.comment, .comment)
        on(.dateAccessed, .lastOpened)
        for column: Column in [.dateAdded, .tags, .cloudStatus, .sharedBy, .modifiedBy, .version] {
            on(column, .finder)
        }
        if !visibleMediaFields().isEmpty { request.insert(.media) }
        return request
    }

    /// The media metadata fields whose columns are currently shown.
    private func visibleMediaFields() -> MediaColumns.Fields {
        guard allowsLocalMetadata else { return [] }
        var fields: MediaColumns.Fields = []
        let map: [(Column, MediaColumns.Fields)] = [
            (.dimensions, .dimensions), (.dateTaken, .dateTaken), (.camera, .camera),
            (.duration, .duration),
            (.artist, .artist), (.album, .album), (.pages, .pages), (.codec, .codec),
            (.bitRate, .bitRate),
        ]
        for (column, field) in map {
            if let col = tableView.tableColumn(withIdentifier: .init(column.rawValue)),
                !col.isHidden
            {
                fields.insert(field)
            }
        }
        return fields
    }

    /// Compute the visible metadata columns off-main, then cache and redraw. Skips entirely
    /// when none are shown (the common case), so it costs nothing by default.
    func refreshExtendedColumnsAsync() {
        refreshExtrasColumns()
        extendedGeneration += 1
        extendedInfo.removeAll(keepingCapacity: true)
        pendingExtendedReads.removeAll(keepingCapacity: true)
        guard !visibleExtendedRequest().isEmpty else { return }
        let generation = extendedGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.extendedGeneration == generation else { return }
            self.reloadExtendedAppearance()
        }
    }

    @objc private func syncExtrasColumns() {
        let available = ExtrasContributions.columns
        let ids = Set(available.map { ExtrasContributions.identifier($0.handler) })
        for column in tableView.tableColumns
        where column.identifier.rawValue.hasPrefix("extras.")
            && !ids.contains(column.identifier.rawValue)
        {
            tableView.removeTableColumn(column)
        }
        if !ids.isEmpty {
            for contribution in available {
                let id = NSUserInterfaceItemIdentifier(
                    ExtrasContributions.identifier(contribution.handler))
                guard tableView.tableColumn(withIdentifier: id) == nil else { continue }
                let column = NSTableColumn(identifier: id)
                column.title = contribution.title
                column.width = 150
                column.isHidden = !(deliveredViewOptions?.columns?.contains(id.rawValue) ?? false)
                tableView.addTableColumn(column)
            }
        }
        tableView.headerView?.menu = makeHeaderMenu()
        refreshExtrasColumns()
    }

    private func refreshExtrasColumns() {
        let handlers = ExtrasContributions.columns.map(\.handler).filter {
            tableView.tableColumn(withIdentifier: .init(ExtrasContributions.identifier($0)))?
                .isHidden == false
        }
        extrasColumns.refresh(
            folder: allowsLocalMetadata ? directoryURL : nil, entries: entries, handlers: handlers
        ) { [weak self] in
            guard let self, !handlers.isEmpty else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            guard visible.location != NSNotFound, visible.length > 0 else { return }
            let columns = IndexSet(
                tableView.tableColumns.indices.filter {
                    tableView.tableColumns[$0].identifier.rawValue.hasPrefix("extras.")
                })
            tableView.reloadData(
                forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)),
                columnIndexes: columns)
        }
    }

    private func reloadExtendedAppearance() {
        guard editingEntry == nil else {
            deferredCosmeticReload = true
            return
        }
        reloadAppearancePreservingState {}
    }

    private func extendedValue(for entry: FileEntry) -> FileColumns.Extended? {
        guard allowsLocalMetadata else { return nil }
        let key = Self.key(base: entry.location ?? directoryURL?.path, name: entry.name)
        if let info = extendedInfo[key] { return info }
        guard key.hasPrefix("/"), pendingExtendedReads.count < 512 else { return nil }
        pendingExtendedReads.insert(key)
        if !extendedReadScheduled {
            extendedReadScheduled = true
            DispatchQueue.main.async { [weak self] in self?.flushExtendedReads() }
        }
        return nil
    }

    private func flushExtendedReads() {
        extendedReadScheduled = false
        let keys = pendingExtendedReads
        pendingExtendedReads.removeAll(keepingCapacity: true)
        let request = visibleExtendedRequest()
        let mediaFields = visibleMediaFields()
        guard allowsLocalMetadata, !request.isEmpty, !keys.isEmpty else { return }
        let generation = extendedGeneration
        let localGeneration = localMetadataGeneration
        let localGen = localMetadataGen
        #if DEBUG
        debugExtendedReadRequests += keys.count
        #endif
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var result: [String: FileColumns.Extended] = [:]
            result.reserveCapacity(keys.count)
            for key in keys {
                guard localGen.isCurrent(localGeneration) else { return }
                result[key] = FileColumns.gather(
                    URL(fileURLWithPath: key), request, mediaFields: mediaFields)
            }
            DispatchQueue.main.async {
                guard let self, self.allowsLocalMetadata,
                    self.extendedGeneration == generation,
                    self.localMetadataGeneration == localGeneration
                else { return }
                if self.extendedInfo.count > 4096 {
                    self.extendedInfo.removeAll(keepingCapacity: true)
                }
                self.extendedInfo.merge(result) { _, new in new }
                self.reloadExtendedAppearance()
            }
        }
    }

    // Name decoration (git badge + tag dots) lives in the shared `FileNameDecoration` so the
    // list and column views render identically.

    /// Badge for online-only (dataless) cloud placeholders.
    private static let cloudIcon: NSImage =
        NSImage(
            systemSymbolName: "icloud.and.arrow.down",
            accessibilityDescription: L("list.onlineOnly", "Online only"))
        ?? NSImage()

    /// A type icon for the entry, cached by extension (via the shared FileIconCache so the
    /// list, column, and tree views share one cache) so scrolling a huge directory never does
    /// per-row disk work.

    /// The measured default last given to each date column. A wanted width still equal to it
    /// was never dragged by the user, so it follows a change of format, font or language.
    private var measuredDateWidths: [String: CGFloat] = [:]

    /// Seed a value column's wanted width: its fixed default, or for a date column the width
    /// that shows a full date, within the column's own minimum and maximum.
    private func seedWantedWidth(_ col: NSTableColumn) {
        let id = col.identifier.rawValue
        guard let column = Column(rawValue: id) else { return }
        switch column {
        case .date, .dateCreated, .dateAccessed, .dateAdded, .dateTaken:
            let fitting = DateColumnWidth.fitting(dateFormatter, fontSize: listFontSize)
            let measured = min(max(column.width, fitting), col.maxWidth)
            if wantedWidths[id] == nil || wantedWidths[id] == measuredDateWidths[id] {
                wantedWidths[id] = measured
            }
            measuredDateWidths[id] = measured
        default:
            if wantedWidths[id] == nil { wantedWidths[id] = column.width }
        }
    }
}

/// A lock-guarded generation counter, readable from a background queue so an
/// in-flight computation can detect it has been superseded and stop.
final class GenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func bump() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    func isCurrent(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == generation
    }
}

/// A list row that paints a faint wash of its label color behind the content, so a
/// tagged file reads as a colored row (not just a dot). Skipped while selected so the
/// selection highlight stays clear.
final class TintRowView: FrozenRowView {
    var tint: NSColor? {
        didSet { if tint != oldValue { needsDisplay = true } }
    }

    /// The themed row background (see FileListController.themedRowFill), or nil for AppKit's.
    var themedFill: NSColor? {
        didSet { if themedFill != oldValue { needsDisplay = true } }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        if let themedFill {
            themedFill.setFill()
            dirtyRect.fill()
        } else {
            super.drawBackground(in: dirtyRect)
        }
        guard let tint, !isSelected else { return }
        tint.withAlphaComponent(0.16).setFill()
        dirtyRect.fill()
    }

    /// Recolor the selection with the skin's accent when one is set; otherwise the stock look.
    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected, let accent = ThemeManager.shared.customAccent else {
            super.drawSelection(in: dirtyRect)
            return
        }
        (isEmphasized ? accent : accent.withAlphaComponent(0.55)).setFill()
        dirtyRect.fill()
    }
}
