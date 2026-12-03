// Offscreen check for the frozen Name column (Mission 69). Compiled together with
// Sources/Pathem/FrozenNameColumn.swift by scripts/check_frozen_column.sh. It builds a real
// NSTableView in an NSScrollView with no NSApplication and no window, so it is safe on the host.
//
// Pass `--plant unpin` or `--plant noshield` to run a known-bad control: the check must fail.
import AppKit

/// Control: the regression this feature fixes (pinning never applied).
final class UnpinnedRow: FrozenRowView { override func applyPin() {} }
/// Control: pinned but nothing opaque behind it.
final class NoShieldRow: FrozenRowView {
    override func applyPin() {
        super.applyPin()
        subviews.compactMap { $0 as? FrozenShield }.forEach { $0.isHidden = true }
    }
}

final class Source: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let plant: String?
    init(plant: String?) { self.plant = plant }
    func numberOfRows(in t: NSTableView) -> Int { 6 }
    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view: FrozenRowView =
            plant == "unpin" ? UnpinnedRow() : plant == "noshield" ? NoShieldRow() : FrozenRowView()
        view.frozenColumnID = .init("name")
        return view
    }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let id = c!.identifier
        let cell = NSTableCellView()
        cell.identifier = id
        let field = NSTextField(labelWithString: id.rawValue == "name" ? "N\(row)" : "WWWWWWWWWWWW")
        field.font = .boldSystemFont(ofSize: 15)
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        field.leadingAnchor.constraint(equalTo: cell.leadingAnchor).isActive = true
        field.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        return cell
    }
}

@MainActor
func runCheck() {
    let planted = CommandLine.arguments.last.flatMap {
        ["unpin", "noshield"].contains($0) ? $0 : nil
    }
    var failures: [String] = []
    func check(_ ok: Bool, _ what: String) {
        print(ok ? "PASS" : "FAIL", what)
        if !ok { failures.append(what) }
    }

    let source = Source(plant: planted)
    let table = NSTableView()
    table.style = .inset
    table.columnAutoresizingStyle = .noColumnAutoresizing
    table.usesAlternatingRowBackgroundColors = true
    for (name, width) in [
        ("name", 150), ("a", 120), ("b", 120), ("c", 120), ("d", 120), ("e", 120),
    ] {
        let column = NSTableColumn(identifier: .init(name))
        column.title = name
        column.width = CGFloat(width)
        table.addTableColumn(column)
    }
    let header = FrozenHeaderView(frame: NSRect(x: 0, y: 0, width: 100, height: 28))
    header.frozenColumnID = .init("name")
    table.headerView = header
    table.dataSource = source
    table.delegate = source
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 200))
    scroll.documentView = table
    scroll.hasHorizontalScroller = true
    scroll.appearance = NSAppearance(named: .aqua)
    scroll.layoutSubtreeIfNeeded()
    let headerClip = scroll.subviews.compactMap { $0 as? NSClipView }.first {
        $0.documentView === header
    }!

    func scrollSideways(to x: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        headerClip.scroll(to: NSPoint(x: x, y: 0))  // a window does this; there is none here
        // What the app's clip-bounds observer does.
        for row in 0..<6 {
            (table.rowView(atRow: row, makeIfNecessary: true) as? FrozenRowView)?.applyPin()
        }
    }
    func screenX(_ id: String, row: Int = 0) -> CGFloat {
        let rowView = table.rowView(atRow: row, makeIfNecessary: true)!
        let cell = rowView.subviews.first { $0.identifier?.rawValue == id }!
        return scroll.convert(cell.frame, from: rowView).minX
    }
    func headerX(_ column: Int) -> CGFloat {
        scroll.convert(header.headerRect(ofColumn: column), from: header).minX
    }

    let home = (
        name: screenX("name"), other: screenX("b"), header: headerX(0), otherHeader: headerX(2)
    )
    // Pinned flush with the viewport edge: the column's natural left inset is given up.
    let inset = table.rect(ofColumn: 0).minX
    let pinnedName = home.name - inset
    let pinnedHeader = home.header - inset

    // 1/2. Pinned cell and header stay at the left edge while another column moves.
    scrollSideways(to: 250)
    check(
        abs(screenX("name") - pinnedName) < 0.5,
        "name cell stays at its left-edge x (\(screenX("name")) vs \(pinnedName))")
    check(
        abs(screenX("b") - (home.other - 250)) < 0.5,
        "another column scrolls by the offset (\(screenX("b")))")
    check(
        abs(headerX(0) - pinnedHeader) < 0.5,
        "name header stays at the left edge (\(headerX(0)) vs \(pinnedHeader))")
    check(abs(headerX(2) - (home.otherHeader - 250)) < 0.5, "another header scrolls by the offset")
    check(
        header.column(at: NSPoint(x: 250 + 20, y: 5)) == 0,
        "a point over the pinned title belongs to the name column")

    // 3. Survives relayout, a column resize and a data reload (AppKit re-lays out the cells).
    table.rowView(atRow: 0, makeIfNecessary: true)!.needsLayout = true
    table.layoutSubtreeIfNeeded()
    check(abs(screenX("name") - pinnedName) < 0.5, "pin survives a relayout")
    table.tableColumns[1].width = 140
    table.layoutSubtreeIfNeeded()
    scrollSideways(to: 250)
    check(abs(screenX("name") - pinnedName) < 0.5, "pin survives a column resize")
    table.reloadData()
    table.layoutSubtreeIfNeeded()
    scrollSideways(to: 250)
    check(abs(screenX("name") - pinnedName) < 0.5, "pin survives a reload")

    // 4. Name cell is the topmost cell.
    let rowView = table.rowView(atRow: 0, makeIfNecessary: true)!
    let order = rowView.subviews.map {
        $0 is FrozenShield ? "shield" : ($0.identifier?.rawValue ?? "?")
    }
    check(order.last == "name", "name cell is topmost (\(order))")

    // 5. Pixels: beside the name text the pinned area must be plain row color, not other text.
    let rep = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds)!
    scroll.cacheDisplay(in: scroll.bounds, to: rep)
    var colors = Set<String>()
    for row in 1..<5 {  // striped and unstriped rows both (row 0 sits under the header)
        let rv = table.rowView(atRow: row, makeIfNecessary: true)!
        let cell = rv.subviews.first { $0.identifier?.rawValue == "name" }!
        let cellFrame = scroll.convert(cell.frame, from: rv)
        let y = Int(cellFrame.midY)
        for x in 30..<146 {  // past the name text, inside the 150pt pinned column, before its separator
            for dy in -6...6 {
                if let c = rep.colorAt(x: x, y: y + dy)?.usingColorSpace(.sRGB) {
                    colors.insert(
                        "\(row % 2):\(Int(c.redComponent * 255)),\(Int(c.greenComponent * 255)),\(Int(c.blueComponent * 255))"
                    )
                }
            }
        }
    }
    if let png = rep.representation(using: .png, properties: [:]),
        let dir = ProcessInfo.processInfo.environment["FROZEN_PNG_DIR"]
    {
        try? png.write(to: URL(fileURLWithPath: dir + "/\(planted ?? "green").png"))
    }
    check(
        colors.count <= 2,
        "pinned column background is opaque: \(colors.count) row colors in the gap (<= 2, one per row parity)"
    )

    // 6. Scrolled back: natural positions, shield hidden.
    scrollSideways(to: 0)
    check(
        abs(screenX("name") - home.name) < 0.5 && abs(screenX("b") - (home.other + 20)) < 0.5,
        "unscrolled layout is natural (\(screenX("name")), \(screenX("b")) vs \(home.name), \(home.other))"
    )
    check(
        !table.rowView(atRow: 0, makeIfNecessary: true)!.subviews.contains {
            ($0 as? FrozenShield)?.isHidden == false
        }, "shield hidden when unscrolled")

    // 7. A too-wide column is not pinned.
    table.tableColumns[0].width = 400
    table.layoutSubtreeIfNeeded()
    scrollSideways(to: 250)
    check(
        abs(screenX("name") - (home.name - 250)) < 0.5,
        "a column over 75% of the viewport is not pinned")

    print(failures.isEmpty ? "ALL PASS" : "FAILED \(failures.count)")
    exit(failures.isEmpty ? 0 : 1)
}

MainActor.assumeIsolated { runCheck() }
