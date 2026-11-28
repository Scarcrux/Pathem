import AppKit
import Testing

@testable import Pathem

/// Mission 53 task 3: the empty area below the last row must be plain background. Offscreen:
/// each table is rendered into a bitmap and the pixels under the last row are sampled.
///
/// Controls (a gate never seen red is not known to work):
/// - plain NSTableView with `.inset` style and stripes: expected known-bad, but it renders CLEAN
///   offscreen (recorded negative result: it cannot convict the six plain tables, and they are
///   not changed). AppKit's own drawBackground path stops at the rows; the ghost bands appear
///   only when a subclass overrides drawBackground(inClipRect:) and calls super;
/// - a subclass that only overrides drawBackground and calls super: must read as bad (this is
///   the mechanism, and the control that does discriminate);
/// - the same table with `.plain` style is known good;
/// - KeyTableView with the fix bypassed must read as bad;
/// - KeyTableView must read as good.
@MainActor
@Suite(.serialized)
struct GhostBandTests {
    final class Source: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        let count: Int
        init(count: Int) { self.count = count }
        func numberOfRows(in tableView: NSTableView) -> Int { count }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
            -> NSView?
        {
            let field = NSTextField(labelWithString: "Row \(row)")
            return field
        }
    }

    final class OverrideCallsSuper: NSTableView {
        override func drawBackground(inClipRect clipRect: NSRect) {
            super.drawBackground(inClipRect: clipRect)
        }
    }

    struct Reading {
        /// Distinct colors (quantized to 1/255 steps) in the empty area below the last row.
        let emptyDistinct: Int
        /// Distinct colors inside the rows area; proves the render drew stripes at all.
        let rowsDistinct: Int
    }

    private func render(
        _ table: NSTableView, source: Source, dark: Bool, rows: Int = 4
    ) -> Reading {
        _ = NSApplication.shared
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.width = 300
        table.addTableColumn(column)
        table.headerView = nil
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = source
        table.delegate = source
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 300))
        scroll.documentView = table
        scroll.hasVerticalScroller = false
        scroll.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        table.reloadData()
        scroll.layoutSubtreeIfNeeded()
        table.layoutSubtreeIfNeeded()
        let lastBottom = table.rect(ofRow: rows - 1).maxY
        let scale = 2
        let width = Int(scroll.bounds.width) * scale
        let height = Int(scroll.bounds.height) * scale
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = scroll.bounds.size
        scroll.cacheDisplay(in: scroll.bounds, to: rep)
        func distinct(yFrom: Int, yTo: Int) -> Int {
            var seen = Set<UInt32>()
            let inset = 12 * scale  // skip rounded edges and the scroll view's border
            for y in yFrom..<yTo {
                for x in inset..<(width - inset) {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
                    else { continue }
                    let r = UInt32((color.redComponent * 255).rounded())
                    let g = UInt32((color.greenComponent * 255).rounded())
                    let b = UInt32((color.blueComponent * 255).rounded())
                    seen.insert(r << 16 | g << 8 | b)
                }
            }
            return seen.count
        }
        // The scroll view is not flipped, but the table is; bitmap row 0 is the top.
        let rowsBottomPixel = Int(lastBottom) * scale
        let emptyFrom = rowsBottomPixel + 8 * scale
        let emptyTo = height - 8 * scale
        precondition(emptyTo > emptyFrom + 40, "no empty area to sample")
        // Row interiors carry text; sample a text-free strip at the right of each row.
        var rowsSeen = Set<UInt32>()
        for y in stride(from: 4 * scale, to: rowsBottomPixel - 2 * scale, by: 1) {
            for x in (width - 60 * scale)..<(width - 20 * scale) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
                else { continue }
                let key =
                    UInt32((color.redComponent * 255).rounded()) << 16
                    | UInt32((color.greenComponent * 255).rounded()) << 8
                    | UInt32((color.blueComponent * 255).rounded())
                rowsSeen.insert(key)
            }
        }
        return Reading(
            emptyDistinct: distinct(yFrom: emptyFrom, yTo: emptyTo), rowsDistinct: rowsSeen.count)
    }

    private func reading(_ kind: String, dark: Bool) -> Reading {
        let source = Source(count: 4)
        let table: NSTableView
        switch kind {
        case "inset-plain-table":
            table = NSTableView()
            table.style = .inset
        case "override-calls-super":
            table = OverrideCallsSuper()
            table.style = .inset
        case "plain-style-table":
            table = NSTableView()
            table.style = .plain
        case "key-table-bypassed":
            table = KeyTableView()
            table.style = .inset
            KeyTableView.debugBypassStripeClamp = true
        default:
            table = KeyTableView()
            table.style = .inset
        }
        defer { KeyTableView.debugBypassStripeClamp = false }
        table.rowHeight = 24
        return render(table, source: source, dark: dark)
    }

    @Test(arguments: [false, true])
    func instrumentSeesStripesInRows(dark: Bool) {
        // Without this, a blank render would pass every "clean below the rows" check.
        #expect(reading("key-table", dark: dark).rowsDistinct >= 2)
    }

    @Test(arguments: [false, true])
    func keyTableIsCleanBelowLastRow(dark: Bool) {
        let r = reading("key-table", dark: dark)
        print("GHOSTBAND key-table dark=\(dark) empty=\(r.emptyDistinct) rows=\(r.rowsDistinct)")
        #expect(r.emptyDistinct == 1)
    }

    @Test(arguments: [false, true])
    func plainStyleIsCleanBelowLastRow(dark: Bool) {
        let r = reading("plain-style-table", dark: dark)
        print("GHOSTBAND plain-style dark=\(dark) empty=\(r.emptyDistinct) rows=\(r.rowsDistinct)")
        #expect(r.emptyDistinct == 1)
    }

    @Test(arguments: [false, true])
    func bypassedKeyTableReadsAsBad(dark: Bool) {
        let r = reading("key-table-bypassed", dark: dark)
        print("GHOSTBAND key-bypassed dark=\(dark) empty=\(r.emptyDistinct) rows=\(r.rowsDistinct)")
        #expect(r.emptyDistinct > 1)
    }

    @Test(arguments: [false, true])
    func insetPlainTableRendersCleanOffscreen(dark: Bool) {
        let r = reading("inset-plain-table", dark: dark)
        print("GHOSTBAND inset-plain dark=\(dark) empty=\(r.emptyDistinct) rows=\(r.rowsDistinct)")
        // Negative result, pinned: if this ever turns bad offscreen, the plain tables are
        // convicted and must be fixed with drawStripesOnlyBehindRows.
        #expect(r.emptyDistinct == 1)
    }

    @Test(arguments: [false, true])
    func overrideCallingSuperReadsAsBad(dark: Bool) {
        let r = reading("override-calls-super", dark: dark)
        print(
            "GHOSTBAND override-super dark=\(dark) empty=\(r.emptyDistinct) rows=\(r.rowsDistinct)")
        #expect(r.emptyDistinct > 1)
    }
}
