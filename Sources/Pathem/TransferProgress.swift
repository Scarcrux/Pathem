import AppKit
import PathemEngine

/// Thread-safe shared state for a running transfer: the background op writes the
/// latest `progress`, the main thread reads it for the bar/labels and sets
/// `cancelled` from the Cancel button.
final class TransferState: @unchecked Sendable {
    private let lock = NSLock()
    private var _progress = FileOperations.Progress()
    private var _cancelled = false

    var progress: FileOperations.Progress {
        lock.lock()
        defer { lock.unlock() }
        return _progress
    }
    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _cancelled
    }
    func setProgress(_ value: FileOperations.Progress) {
        lock.lock()
        _progress = value
        lock.unlock()
    }
    func cancel() {
        lock.lock()
        _cancelled = true
        lock.unlock()
    }
}

/// A progress row for copy/move: a determinate byte bar, the current file, a
/// "42 MB of 380 MB", the live transfer speed, and an ETA, plus Cancel. Shown only
/// when a transfer runs long enough to matter (the browser defers it), so quick
/// operations never flash a row.
@MainActor
final class TransferProgress: NSObject {
    private let panel: NSPanel
    private let bar = NSProgressIndicator()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let cancelButton = NSButton(
        title: L("common.cancel", "Cancel"), target: nil, action: nil)

    private weak var tray: TransferTray?
    private let row = NSVisualEffectView()
    private var showing = false
    private var verb = ""

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
    private static let etaFormatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.allowedUnits = [.hour, .minute, .second]
        f.maximumUnitCount = 2
        f.includesApproximationPhrase = false
        return f
    }()

    override init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 148),
            styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        build()
    }

    private func build() {
        panel.title = L("progress.windowTitle", "Transferring")
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        // A long name must truncate inside the fixed-width panel; at the default compression
        // priority the label's intrinsic width forces the panel to grow to fit the whole name.
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        bar.style = .bar
        bar.isIndeterminate = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.keyEquivalent = "\u{1b}"  // Esc
        cancelButton.translatesAutoresizingMaskIntoConstraints = false

        let content = row
        content.material = .popover
        content.blendingMode = .withinWindow
        content.wantsLayer = true
        content.layer?.cornerRadius = 10
        content.frame = panel.contentView!.bounds
        content.autoresizingMask = [.width, .height]
        panel.contentView = content
        [titleLabel, bar, detailLabel, cancelButton].forEach(content.addSubview)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            titleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            bar.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            detailLabel.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            detailLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            detailLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            cancelButton.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 12),
            cancelButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
        ])
    }

    func begin(verb: String, over window: NSWindow?, onCancel: @escaping () -> Void) {
        self.verb = verb
        if showing { end() }
        self.onCancel = onCancel
        cancelButton.isEnabled = true
        bar.minValue = 0
        bar.maxValue = 1
        bar.doubleValue = 0
        titleLabel.stringValue = verb
        detailLabel.stringValue = ""
        showing = true
        if let content = window?.contentView {
            cancelButton.keyEquivalent = ""
            panel.contentView = nil
            let tray =
                content.subviews.compactMap { $0 as? TransferTray }.first
                ?? TransferTray(host: content)
            self.tray = tray
            tray.add(row)
        } else {
            cancelButton.keyEquivalent = "\u{1b}"
            row.translatesAutoresizingMaskIntoConstraints = true
            row.frame = NSRect(x: 0, y: 0, width: 460, height: 148)
            panel.contentView = row
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private var onCancel: (() -> Void)?

    /// Update from the latest snapshot. `bytesPerSecond` is the smoothed transfer rate
    /// (0 if not yet known), used for the speed readout and ETA.
    func update(_ progress: FileOperations.Progress, bytesPerSecond: Double) {
        guard showing, cancelButton.isEnabled else { return }
        let total = max(progress.totalBytes, 1)
        bar.doubleValue = min(1, Double(progress.completedBytes) / Double(total))

        let file = progress.currentFile.isEmpty ? "" : " " + progress.currentFile
        titleLabel.stringValue = verb + file

        let done = Self.byteFormatter.string(fromByteCount: progress.completedBytes)
        let all = Self.byteFormatter.string(fromByteCount: progress.totalBytes)
        var parts = [String(format: L("progress.ofBytes", "%@ of %@"), done, all)]
        if bytesPerSecond > 1 {
            parts.append(Self.byteFormatter.string(fromByteCount: Int64(bytesPerSecond)) + "/s")
            let remaining = Double(progress.totalBytes - progress.completedBytes)
            if remaining > 0, let eta = Self.etaFormatter.string(from: remaining / bytesPerSecond) {
                parts.append(String(format: L("progress.timeLeft", "%@ left"), eta))
            }
        }
        detailLabel.stringValue = parts.joined(separator: "  ·  ")
    }

    func end() {
        guard showing else { return }
        showing = false
        if let tray {
            tray.remove(row)
            self.tray = nil
        } else {
            panel.orderOut(nil)
        }
        onCancel = nil
    }

    @objc private func cancelClicked() {
        cancelButton.isEnabled = false
        titleLabel.stringValue = L("progress.cancelling", "Cancelling…")
        onCancel?()
    }

    #if DEBUG
    var debugRow: NSView { row }
    var debugPanel: NSPanel { panel }
    var debugCancel: NSButton { cancelButton }
    var debugBar: NSProgressIndicator { bar }
    var debugControls: [NSView] { [titleLabel, bar, detailLabel, cancelButton] }
    #endif
}

/// One scrollable overlay per browser. Leave the rest of the pane available to input.
@MainActor
private final class TransferTray: NSScrollView {
    private let rows = NSStackView()
    private var preferredHeight: NSLayoutConstraint!

    init(host: NSView) {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(self)
        rows.orientation = .vertical
        rows.spacing = 6
        rows.translatesAutoresizingMaskIntoConstraints = false
        documentView = rows
        preferredHeight = heightAnchor.constraint(equalToConstant: 148)
        preferredHeight.priority = .defaultHigh
        let width = widthAnchor.constraint(equalToConstant: 460)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -12),
            widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -24),
            heightAnchor.constraint(lessThanOrEqualTo: host.heightAnchor, multiplier: 0.5),
            preferredHeight, width,
            rows.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            rows.topAnchor.constraint(equalTo: contentView.topAnchor),
            rows.widthAnchor.constraint(equalTo: contentView.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ row: NSView) {
        row.translatesAutoresizingMaskIntoConstraints = false
        if !row.constraints.contains(where: { $0.firstAttribute == .height }) {
            row.heightAnchor.constraint(equalToConstant: 148).isActive = true
        }
        rows.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        preferredHeight.constant = CGFloat(rows.arrangedSubviews.count) * 154 - 6
        superview?.layoutSubtreeIfNeeded()
        row.scrollToVisible(row.bounds)
    }

    func remove(_ row: NSView) {
        rows.removeArrangedSubview(row)
        row.removeFromSuperview()
        if rows.arrangedSubviews.isEmpty {
            removeFromSuperview()
        } else {
            preferredHeight.constant = CGFloat(rows.arrangedSubviews.count) * 154 - 6
        }
    }
}
