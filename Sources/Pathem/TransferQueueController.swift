import AppKit
import PathemEngine

/// A persistent, non-modal transfer manager: queued/running/finished jobs in a list you
/// can reorder (drag pending rows to change what runs next), cancel individually or all
/// at once, and clear when done. Jobs run one at a time; cancelling a running job
/// terminates its out-of-process tool via Task cancellation. Drop-in for the old modal
/// sheet: `run(items:title:over:completion:)` keeps the same shape.
@MainActor
final class TransferQueueController: NSObject, NSTableViewDataSource, NSTableViewDelegate,
    NSWindowDelegate
{
    struct Item {
        let name: String
        /// Total bytes (0 if unknown), for a determinate per-job bar.
        var totalBytes: Int64 = 0
        /// A local file whose growing size tracks progress (downloads write here). nil for
        /// uploads, where there's no local target to poll, so the bar stays indeterminate.
        var progressFile: URL? = nil
        var progress: Progress? = nil
        var onFinish: ((Error?, Bool) -> Void)? = nil
        let run: () async throws -> Void
    }

    private enum State { case queued, running, done, failed, cancelled }

    private final class Job {
        let id = UUID()
        let name: String
        let batch: UUID
        var totalBytes: Int64
        let progressFile: URL?
        let progress: Progress?
        let onFinish: ((Error?, Bool) -> Void)?
        let run: () async throws -> Void
        var state: State = .queued
        var transferred: Int64 = 0  // updated by the poll timer while running
        init(
            name: String, batch: UUID, totalBytes: Int64, progressFile: URL?,
            progress: Progress? = nil, onFinish: ((Error?, Bool) -> Void)? = nil,
            run: @escaping () async throws -> Void
        ) {
            self.name = name
            self.batch = batch
            self.totalBytes = totalBytes
            self.progressFile = progressFile
            self.progress = progress
            self.onFinish = onFinish
            self.run = run
        }
    }
    private var progressTimer: Timer?

    private struct Batch {
        var remaining: Int
        var failures: [(String, Error)] = []
        var cancelled = false
        let completion: ([(String, Error)], Bool) -> Void
    }

    private let window: NSWindow
    var debugWindowNumber: Int { window.windowNumber }
    private let table = NSTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let pauseButton = NSButton()
    private let retryButton = NSButton()
    private var jobs: [Job] = []
    private var batches: [UUID: Batch] = [:]
    private var currentJob: Job?
    private var currentTask: Task<Void, Never>?
    /// When paused, the running job finishes but no new one starts (queue-level pause; pausing
    /// an in-flight transfer to resume mid-stream needs provider range/reget support).
    private var isPaused = false
    /// A Clear All is waiting on the running job's async cancellation before dropping its row.
    private var clearAllPending = false
    /// Called when a retried job's (fresh single-item) batch finishes, so the browser can
    /// reload the affected panes and report any failure -- the original batch completion has
    /// already fired and been discarded by then.
    var onRetryComplete: (([(String, Error)], Bool) -> Void)?
    private static let dragType = NSPasteboard.PasteboardType("com.scarcrux.pathem.transferRow")

    override init() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 320),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
            defer: true)
        super.init()
        window.title = L("queue.title", "Transfers")
        window.delegate = self
        window.isReleasedWhenClosed = false
        build()
    }

    /// Enqueue a batch of transfers, show the window, and call `completion` (failures,
    /// cancelled) when this batch finishes. `window` is accepted for call-site parity.
    func run(
        _ items: [Item], title: String, over window: NSWindow,
        completion: @escaping ([(String, Error)], Bool) -> Void
    ) {
        guard !items.isEmpty else {
            completion([], false)
            return
        }
        let batchID = UUID()
        batches[batchID] = Batch(remaining: items.count, completion: completion)
        jobs.append(
            contentsOf: items.map {
                Job(
                    name: $0.name, batch: batchID, totalBytes: $0.totalBytes,
                    progressFile: $0.progressFile, progress: $0.progress,
                    onFinish: $0.onFinish, run: $0.run)
            })
        statusLabel.stringValue = title
        table.reloadData()
        if !self.window.isVisible { self.window.centerOverMainWindow() }
        self.window.makeKeyAndOrderFront(nil)
        pump()
    }

    /// Bring the transfer manager forward (Tools menu).
    func showWindow() {
        if !window.isVisible { window.centerOverMainWindow() }
        window.makeKeyAndOrderFront(nil)
        updateStatus()
    }

    // MARK: Processing

    private func pump() {
        guard currentJob == nil else { return }  // one at a time
        guard !isPaused else {
            updateStatus()
            return
        }  // hold the queue; don't start the next
        guard let next = jobs.first(where: { $0.state == .queued }) else {
            updateStatus()
            return
        }
        next.state = .running
        currentJob = next
        table.reloadData()
        updateStatus()
        startProgressTimer(for: next)
        currentTask = Task { @MainActor in
            var failure: Error?
            do { try await next.run() } catch { failure = error }
            self.finish(
                next, failure: Task.isCancelled ? nil : failure, cancelled: Task.isCancelled)
        }
    }

    /// Poll explicit protocol progress or a growing download file and refresh the job row.
    private func startProgressTimer(for job: Job) {
        progressTimer?.invalidate()
        progressTimer = nil
        guard job.progress != nil || (job.progressFile != nil && job.totalBytes > 0) else { return }
        // Capture only `self` (a Sendable @MainActor class); re-fetch the job from currentJob
        // inside so no non-Sendable value crosses into the @Sendable timer block.
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let job = self.currentJob, job.state == .running else { return }
                if let progress = job.progress, progress.totalUnitCount > 0 {
                    job.totalBytes = progress.totalUnitCount
                    job.transferred = progress.completedUnitCount
                } else if let file = job.progressFile {
                    let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    job.transferred = Int64(size)
                }
                if let row = self.jobs.firstIndex(where: { $0 === job }) {
                    self.table.reloadData(
                        forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
                }
            }
        }
    }

    private func finish(_ job: Job, failure: Error?, cancelled: Bool) {
        progressTimer?.invalidate()
        progressTimer = nil
        job.state = cancelled ? .cancelled : (failure == nil ? .done : .failed)
        job.onFinish?(failure, cancelled)
        if var batch = batches[job.batch] {
            batch.remaining -= 1
            if let failure { batch.failures.append((job.name, failure)) }
            if cancelled { batch.cancelled = true }
            if batch.remaining <= 0 {
                batch.completion(batch.failures, batch.cancelled)
                batches[job.batch] = nil
            } else {
                batches[job.batch] = batch
            }
        }
        currentJob = nil
        currentTask = nil
        table.reloadData()
        pump()
        // A Clear All is waiting on the running job's cancellation to land; now that it has,
        // drop this row too so the queue ends up empty.
        if clearAllPending, job.state != .queued, job.state != .running {
            jobs.removeAll { $0 === job }
            clearAllPending = false
            table.reloadData()
            updateStatus()
        }
    }

    /// Cancel a queued or running job.
    private func cancel(_ job: Job) {
        switch job.state {
        case .queued:
            finish(job, failure: nil, cancelled: true)
        case .running:
            currentTask?.cancel()  // finish() runs from the task's cancellation path
        default:
            break
        }
    }

    @objc private func cancelSelected() {
        let row = table.selectedRow
        guard row >= 0, row < jobs.count else { return }
        cancel(jobs[row])
    }

    @objc private func cancelAll() {
        for job in jobs where job.state == .queued { finish(job, failure: nil, cancelled: true) }
        currentTask?.cancel()
    }

    /// Hold the queue (finish the running job, start no more) or resume it.
    @objc private func togglePause() {
        isPaused.toggle()
        updateStatus()  // refreshes the button title + status text
        if !isPaused { pump() }
    }

    /// Re-queue every failed or cancelled job for another attempt.
    @objc private func retryFailed() {
        for job in jobs where job.state == .failed || job.state == .cancelled { retry(job) }
    }

    /// Re-queue one failed/cancelled job as a fresh single-item batch (the original batch
    /// already reported and was discarded). The transfer owns its own staging and cleanup.
    private func retry(_ job: Job) {
        guard job.state == .failed || job.state == .cancelled else { return }
        job.progress?.completedUnitCount = 0
        // A progress path can already belong to another operation; it grants no deletion rights.
        let batchID = UUID()
        batches[batchID] = Batch(
            remaining: 1,
            completion: { [weak self] failures, cancelled in
                self?.onRetryComplete?(failures, cancelled)
            })
        let fresh = Job(
            name: job.name, batch: batchID, totalBytes: job.totalBytes,
            progressFile: job.progressFile, progress: job.progress,
            onFinish: job.onFinish, run: job.run)
        if let index = jobs.firstIndex(where: { $0 === job }) {
            jobs[index] = fresh
        } else {
            jobs.append(fresh)
        }
        table.reloadData()
        pump()
    }

    @objc private func clearFinished() {
        jobs.removeAll { $0.state == .done || $0.state == .failed || $0.state == .cancelled }
        table.reloadData()
        updateStatus()
    }

    /// Empty the whole queue in one click: cancel anything still active (firing each batch's
    /// completion so the browser's in-flight gate releases), then drop every row. A running
    /// job cancels asynchronously, so its row is removed by finish() once cancellation lands.
    @objc private func clearAll() {
        // Cancel queued jobs first (synchronous finish), before arming clearAllPending, so their
        // finish() calls don't consume the flag meant for the running job.
        for job in jobs where job.state == .queued { finish(job, failure: nil, cancelled: true) }
        jobs.removeAll { $0.state != .running }  // drop everything already terminal
        if currentJob != nil {
            clearAllPending = true
            currentTask?.cancel()  // finish() removes the running row when it lands
        }
        isPaused = false
        table.reloadData()
        updateStatus()
    }

    private func updateStatus() {
        let active = jobs.filter { $0.state == .queued || $0.state == .running }.count
        if isPaused && active > 0 {
            statusLabel.stringValue = String(
                format: L("queue.paused", "Paused (%d waiting)"), active)
        } else if active == 0 {
            statusLabel.stringValue = L("queue.idle", "No active transfers")
        } else {
            statusLabel.stringValue = String(format: L("queue.active", "%d in progress"), active)
        }
        updateButtons()
    }

    private func updateButtons() {
        pauseButton.title = isPaused ? L("queue.resume", "Resume") : L("queue.pause", "Pause")
        retryButton.isEnabled = jobs.contains { $0.state == .failed || $0.state == .cancelled }
    }

    func windowWillClose(_ notification: Notification) {}  // keep jobs; window just hides

    /// Smoke check: while paused (so nothing runs), inject a failed job, retry it, and confirm
    /// it is queued again -- exercises both the pause hold and the retry re-queue deterministically.
    func debugPauseRetry() -> Bool {
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try manager.createDirectory(at: scratch, withIntermediateDirectories: false) } catch {
            return false
        }
        defer { try? manager.removeItem(at: scratch) }
        let destination = scratch.appendingPathComponent("destination")
        let original = Data("A different operation created this file.".utf8)
        isPaused = true  // hold the queue so the retried job stays queued instead of running
        let batchID = UUID()
        batches[batchID] = Batch(remaining: 1, completion: { _, _ in })
        var attemptReceipts: [Bool] = []
        let job = Job(
            name: "smoke-retry", batch: batchID, totalBytes: 0, progressFile: destination,
            onFinish: { failure, canceled in attemptReceipts.append(failure == nil && !canceled) },
            run: {})
        job.state = .failed
        jobs.append(job)
        let failedBefore = jobs.contains { $0.name == "smoke-retry" && $0.state == .failed }
        let populated = (try? original.write(to: destination, options: .withoutOverwriting)) != nil
        retryFailed()
        let keptOtherFile = (try? Data(contentsOf: destination)) == original
        // pump() must NOT have started it (pause), so it is queued, not running/done.
        let queuedAfter = jobs.contains { $0.name == "smoke-retry" && $0.state == .queued }
        let didNotRun = !jobs.contains { $0.name == "smoke-retry" && $0.state == .running }
        if let retried = jobs.first(where: { $0.name == "smoke-retry" && $0.state == .queued }) {
            finish(retried, failure: nil, cancelled: false)
        }
        // Clean up the injected + retried jobs and their batches so the smoke run leaves nothing.
        for job in jobs where job.name == "smoke-retry" { batches[job.batch] = nil }
        batches[batchID] = nil
        jobs.removeAll { $0.name == "smoke-retry" }
        isPaused = false
        return failedBefore && populated && keptOtherFile && queuedAfter && didNotRun
            && attemptReceipts == [true]
    }

    // MARK: UI

    private func build() {
        statusLabel.font = .systemFont(ofSize: 11)
        // The status line carries the queue title (often a file name): bound and truncate it
        // instead of letting its intrinsic width stretch the window.
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        statusLabel.textColor = .secondaryLabelColor
        updateStatus()

        pauseButton.title = L("queue.pause", "Pause")
        pauseButton.target = self
        pauseButton.action = #selector(togglePause)
        retryButton.title = L("queue.retry", "Retry Failed")
        retryButton.target = self
        retryButton.action = #selector(retryFailed)
        let cancelButton = NSButton(
            title: L("queue.cancel", "Cancel"), target: self, action: #selector(cancelSelected))
        let cancelAllButton = NSButton(
            title: L("queue.cancelAll", "Cancel All"), target: self, action: #selector(cancelAll))
        let clearButton = NSButton(
            title: L("queue.clear", "Clear Finished"), target: self,
            action: #selector(clearFinished))
        let clearAllButton = NSButton(
            title: L("queue.clearAll", "Clear All"), target: self, action: #selector(clearAll))
        for button in [
            pauseButton, retryButton, cancelButton, cancelAllButton, clearButton, clearAllButton,
        ] {
            button.bezelStyle = .rounded
        }

        for (id, title, width) in [
            ("status", L("queue.statusColumn", "Status"), CGFloat(120)),
            ("name", L("queue.nameColumn", "Item"), 340),
        ] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        table.usesAlternatingRowBackgroundColors = true
        table.registerForDraggedTypes([Self.dragType])
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let buttons = NSStackView(views: [
            statusLabel, NSView(), pauseButton, retryButton, cancelButton, cancelAllButton,
            clearButton, clearAllButton,
        ])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let stack = NSStackView(views: [scroll, buttons])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView?.addSubview(stack)
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: content.topAnchor),
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
                buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            ])
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { jobs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
    {
        guard let tableColumn, row < jobs.count else { return nil }
        let job = jobs[row]
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell =
            (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView)
            ?? {
                let c = NSTableCellView()
                c.identifier = id
                let f = NSTextField(labelWithString: "")
                f.lineBreakMode = .byTruncatingMiddle
                f.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(f)
                c.textField = f
                NSLayoutConstraint.activate([
                    f.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                    f.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                    f.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                ])
                return c
            }()
        if tableColumn.identifier.rawValue == "name" {
            cell.textField?.stringValue = job.name
            cell.textField?.textColor = .labelColor
            return cell
        }
        // Status column: a determinate bar for a running, pollable (download) job; else text.
        if job.state == .running, job.totalBytes > 0, job.progressFile != nil || job.progress != nil
        {
            return progressCell(for: job, in: tableView)
        }
        cell.textField?.stringValue = statusText(job.state)
        cell.textField?.textColor = statusColor(job.state)
        return cell
    }

    private func progressCell(for job: Job, in tableView: NSTableView) -> NSView {
        let id = NSUserInterfaceItemIdentifier("progress")
        let cell: NSTableCellView
        let bar: NSProgressIndicator
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView,
            let existing = reused.subviews.compactMap({ $0 as? NSProgressIndicator }).first
        {
            cell = reused
            bar = existing
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            bar = NSProgressIndicator()
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 1
            bar.controlSize = .small
            bar.style = .bar
            bar.translatesAutoresizingMaskIntoConstraints = false
            let pct = NSTextField(labelWithString: "")
            pct.font = .systemFont(ofSize: 10)
            pct.textColor = .secondaryLabelColor
            pct.alignment = .right
            pct.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(bar)
            cell.addSubview(pct)
            cell.textField = pct
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                bar.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                pct.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 6),
                pct.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                pct.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                pct.widthAnchor.constraint(equalToConstant: 30),
            ])
        }
        let fraction = min(1, Double(job.transferred) / Double(job.totalBytes))
        bar.doubleValue = fraction
        cell.textField?.stringValue = "\(Int(fraction * 100))%"
        return cell
    }

    private func statusText(_ state: State) -> String {
        switch state {
        case .queued: return L("queue.queued", "Queued")
        case .running: return L("queue.running", "Transferring…")
        case .done: return L("queue.done", "Done")
        case .failed: return L("queue.failed", "Failed")
        case .cancelled: return L("queue.cancelled", "Cancelled")
        }
    }

    private func statusColor(_ state: State) -> NSColor {
        switch state {
        case .running: return ThemeManager.shared.accent
        case .done: return .systemGreen
        case .failed: return .systemRed
        case .cancelled, .queued: return .secondaryLabelColor
        }
    }

    // MARK: Drag to reorder

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int)
        -> NSPasteboardWriting?
    {
        guard row < jobs.count, jobs[row].state == .queued else { return nil }  // only reorder pending
        let item = NSPasteboardItem()
        item.setString("\(row)", forType: Self.dragType)
        return item
    }

    func tableView(
        _ tableView: NSTableView, validateDrop info: NSDraggingInfo,
        proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        dropOperation == .above ? .move : []
    }

    func tableView(
        _ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let string = info.draggingPasteboard.string(forType: Self.dragType),
            let from = Int(string), from < jobs.count
        else { return false }
        let job = jobs.remove(at: from)
        let target = from < row ? row - 1 : row
        jobs.insert(job, at: min(max(target, 0), jobs.count))
        table.reloadData()
        return true
    }
}
