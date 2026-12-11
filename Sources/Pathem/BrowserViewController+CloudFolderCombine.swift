import AppKit
import PathemEngine

@MainActor
extension BrowserViewController {
    func cloudFolderCombineSource() -> URL? {
        guard let pane = activePane, !pane.isRemote, !pane.isShowingSmartResults else {
            return nil
        }
        if pane.selectedEntries.isEmpty { return pane.currentURL }
        guard pane.selectedEntries.count == 1 else { return nil }
        return pane.selectedLocalURLs().first
    }

    func combineCloudFolder() {
        let root = CloudFolderCombine.cloudDriveRoot
        guard !fileOperationBusy, let window = view.window, window.attachedSheet == nil,
            let source = cloudFolderCombineSource(),
            let destination = CloudFolderCombine.destination(for: source, in: root)
        else { return }

        let alert = NSAlert()
        alert.messageText = Self.cloudFolderCombineTitle(destination: destination)
        alert.informativeText =
            L(
                "cloudCombine.explanation",
                "iCloud may create a separate folder for files from another Mac."
            ) + "\n\n"
            + String(
                format: L(
                    "cloudCombine.details",
                    "Move the contents of “%@” into “%@”? Items with names already in use and the original folder will stay in place."
                ),
                source.lastPathComponent, destination.lastPathComponent)
        alert.addButton(withTitle: L("common.cancel", "Cancel"))
        let move = alert.addButton(withTitle: L("cloudCombine.move", "Combine"))
        move.keyEquivalent = ""
        fileConfirmationPending = true
        Task { @MainActor [self] in
            defer { fileConfirmationPending = false }
            guard await presentSheet(alert) == .alertSecondButtonReturn,
                !transferInFlight
            else { return }
            guard CloudFolderCombine.destination(for: source, in: root) == destination else {
                presentInfo(
                    L("bvc.moveFailed", "Move failed"),
                    L("cloudCombine.folderChanged", "The source or destination folder changed."))
                return
            }
            let children: [URL]
            do {
                children = try await Task.detached {
                    try FileManager.default.contentsOfDirectory(
                        at: source, includingPropertiesForKeys: nil)
                }.value
            } catch {
                presentInfo(L("bvc.moveFailed", "Move failed"), error.localizedDescription)
                return
            }
            guard !transferInFlight,
                CloudFolderCombine.destination(for: source, in: root) == destination
            else { return }
            guard !children.isEmpty else {
                presentInfo(
                    Self.cloudFolderCombineTitle(destination: destination),
                    L("cloudCombine.empty", "The folder is already empty."))
                return
            }
            // This confirmation promises that existing destination items stay untouched.
            // Do not consult the user's automatic collision preference here.
            fileConfirmationPending = false
            runTransfer(urls: children, into: destination, move: true, resolution: .skip) {
                [weak self] outcome in
                guard let self else { return }
                self.reloadBothSides()
                if !outcome.performed.isEmpty {
                    self.registerUndo(
                        outcome.performed, actionName: L("cloudCombine.move", "Combine"))
                }
                if !outcome.failures.isEmpty {
                    self.presentFailures(
                        outcome.failures, title: L("bvc.moveFailed", "Move failed"))
                }
            }
        }
    }

    static func cloudFolderCombineTitle(destination: URL) -> String {
        String(
            format: L("cloudCombine.title", "Combine into %@…"),
            FileManager.default.displayName(atPath: destination.path))
    }
}
