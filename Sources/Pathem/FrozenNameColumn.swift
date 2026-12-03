import AppKit

/// A pinned ("frozen") column for a view-based `NSTableView`: while the table is scrolled
/// horizontally the column stays at the viewport's left edge and the other columns scroll under it.
///
/// Why this shape (Mission 69, evidence in the commit body): overriding `frameOfCell` or the
/// column rect alone does not move the live cell views, because `NSTableRowView.layout()` assigns
/// their frames from the column geometry on every relayout. So the pin is applied to the row
/// views themselves, after AppKit's own layout, and re-applied from a clip-bounds observer:
///   * `FrozenRowView` shifts the pinned column's cell by `FrozenColumn.shift`, keeps it on top
///     of its siblings, and paints an opaque `FrozenShield` behind it (the row's own stripe,
///     tint and selection) so the cells scrolling underneath do not show through the gaps.
///   * `FrozenHeaderView` reports the shifted header rect for the pinned column and handles its
///     clicks and resize drags itself, because AppKit's header tracking uses unshifted geometry.
/// Nothing here depends on the app: it is plain AppKit, so it can be exercised offscreen.
enum FrozenColumn {
    /// The pinned column is not pinned once it takes more than this share of the viewport; it
    /// would otherwise cover everything it is meant to leave room for.
    static let maxViewportShare: CGFloat = 0.75

    /// How far the pinned column is displaced right of its natural place at the table's current
    /// horizontal scroll offset. Zero when not scrolled, hidden, missing, or too wide to pin.
    @MainActor
    static func shift(in table: NSTableView, columnID: NSUserInterfaceItemIdentifier?) -> CGFloat {
        guard let columnID else { return 0 }
        let index = table.column(withIdentifier: columnID)
        guard index >= 0, !table.tableColumns[index].isHidden,
            let clip = table.enclosingScrollView?.contentView
        else { return 0 }
        let rect = table.rect(ofColumn: index)
        guard rect.width <= clip.bounds.width * maxViewportShare else { return 0 }
        return max(0, clip.bounds.origin.x - rect.minX)
    }
}

/// Row view that pins one column's cell (see `FrozenColumn`). Subclasses keep their own drawing:
/// the shield paints this row through `drawBackground(in:)` / `drawSelection(in:)`.
class FrozenRowView: NSTableRowView {
    var frozenColumnID: NSUserInterfaceItemIdentifier?

    /// The pinned cell's x as AppKit laid it out, and the x this view last wrote. A cell found
    /// anywhere else was moved by AppKit, so its current x is the new natural one.
    private var naturalX: CGFloat?
    private var appliedX: CGFloat?
    private lazy var shield = FrozenShield()

    override func layout() {
        super.layout()
        applyPin()
    }

    /// Place the pinned cell (and its shield) for the table's current scroll offset.
    func applyPin() {
        guard let table = superview as? NSTableView, let id = frozenColumnID,
            let cell = subviews.first(where: { $0.identifier == id })
        else {
            shield.isHidden = true
            return
        }
        var x = cell.frame.minX
        if let appliedX, let naturalX, abs(x - appliedX) < 0.01 { x = naturalX }
        naturalX = x
        let shift = FrozenColumn.shift(in: table, columnID: id)
        if abs(cell.frame.minX - (x + shift)) > 0.01 {
            cell.setFrameOrigin(NSPoint(x: x + shift, y: cell.frame.minY))
        }
        appliedX = x + shift

        guard shift > 0 else {
            shield.isHidden = true
            return
        }
        let column = table.rect(ofColumn: table.column(withIdentifier: id))
        let frame = convert(column.offsetBy(dx: shift, dy: 0), from: table)
        shield.naturalMinX = frame.minX - shift
        shield.row = self
        shield.frame = NSRect(x: frame.minX, y: 0, width: column.width, height: bounds.height)
        shield.isHidden = false
        shield.needsDisplay = true
        // The shield sits above the other cells and below the pinned one. sortSubviews reorders
        // without removing, so an inline-rename editor in the pinned cell keeps first responder.
        if subviews.last !== cell || shield.superview !== self {
            if shield.superview !== self { addSubview(shield) }
            sortSubviews(
                { a, b, context in
                    func rank(_ view: NSView) -> Int {
                        if view is FrozenShield { return 1 }
                        let cell = Unmanaged<NSView>.fromOpaque(context!).takeUnretainedValue()
                        return view === cell ? 2 : 0
                    }
                    let (ra, rb) = (rank(a), rank(b))
                    return ra == rb
                        ? .orderedSame : (ra < rb ? .orderedAscending : .orderedDescending)
                }, context: Unmanaged.passUnretained(cell).toOpaque())
        }
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        if !shield.isHidden { shield.needsDisplay = true }
    }
    override var needsDisplay: Bool {
        didSet { if needsDisplay, !shield.isHidden { shield.needsDisplay = true } }
    }
}

/// Opaque backing behind the pinned cell: a copy of how its row looks at the pinned column's
/// natural position, so stripes, tint and the selection highlight carry across.
final class FrozenShield: NSView {
    weak var row: FrozenRowView?
    var naturalMinX: CGFloat = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        // Unstriped rows paint nothing of their own (the table's background shows through), so
        // start from the table's background. A translucent one (a picture behind the list) cannot
        // hide the cells underneath, so fall back to the window color.
        let base = (row.superview as? NSTableView)?.backgroundColor
        ((base?.alphaComponent ?? 0) >= 0.98 ? base! : NSColor.windowBackgroundColor).setFill()
        bounds.fill()
        NSGraphicsContext.saveGraphicsState()
        let move = NSAffineTransform()
        move.translateX(by: -naturalMinX, yBy: 0)
        move.concat()
        let area = NSRect(x: naturalMinX, y: 0, width: bounds.width, height: bounds.height)
        area.clip()
        row.drawBackground(in: area)
        if row.isSelected, row.selectionHighlightStyle != .none { row.drawSelection(in: area) }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}

/// Header that keeps the pinned column's title at the viewport's left edge. The header lives in
/// its own clip view that scrolls in step with the table, so the table's shift applies as is.
class FrozenHeaderView: NSTableHeaderView {
    var frozenColumnID: NSUserInterfaceItemIdentifier?
    private var suspended = false

    var frozenIndex: Int {
        guard let frozenColumnID, let table = tableView else { return -1 }
        return table.column(withIdentifier: frozenColumnID)
    }
    var frozenShift: CGFloat {
        guard !suspended, let table = tableView else { return 0 }
        return FrozenColumn.shift(in: table, columnID: frozenColumnID)
    }

    override func headerRect(ofColumn column: Int) -> NSRect {
        var rect = super.headerRect(ofColumn: column)
        if column == frozenIndex { rect.origin.x += frozenShift }
        return rect
    }

    override func column(at point: NSPoint) -> Int {
        if frozenShift > 0, headerRect(ofColumn: frozenIndex).contains(point) { return frozenIndex }
        return super.column(at: point)
    }

    /// AppKit's header tracking (sort click, resize, reorder) uses the unshifted column rects, so
    /// a press on the pinned title is handled here: a click sorts, a drag from its right edge
    /// resizes. Reordering the pinned column is left to the unscrolled state.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard frozenShift > 0, let table = tableView, let window,
            headerRect(ofColumn: frozenIndex).contains(point)
        else {
            suspended = true
            defer { suspended = false }
            super.mouseDown(with: event)
            return
        }
        let column = table.tableColumns[frozenIndex]
        let edge = headerRect(ofColumn: frozenIndex).maxX - point.x <= 4
        let startWidth = column.width
        var moved = false
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let now = convert(next.locationInWindow, from: nil)
            if abs(now.x - point.x) > 3 { moved = true }
            if next.type == .leftMouseUp { break }
            if edge && moved {
                column.width = min(
                    column.maxWidth, max(column.minWidth, startWidth + now.x - point.x))
            }
        }
        guard !moved, let prototype = column.sortDescriptorPrototype else { return }
        let current = table.sortDescriptors.first
        table.sortDescriptors = [
            current?.key == prototype.key
                ? (current?.reversedSortDescriptor as? NSSortDescriptor ?? prototype) : prototype
        ]
    }
}
