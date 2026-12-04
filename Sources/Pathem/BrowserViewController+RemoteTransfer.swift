import AppKit
import PathemEngine

// Remote file transfer: download/upload between a remote pane and the local disk,
// browsing an archive, opening a remote file, and the transfer-queue reporting.
// Split out of BrowserViewController.
extension BrowserViewController {
    // MARK: - Remote file transfer

    /// Download the selected remote files (in the active remote pane) to a folder.
    func downloadSelectedRemote() {
        guard let pane = activePane, let ctx = pane.remoteContext, let window = view.window else {
            NSSound.beep()
            return
        }
        let entries = pane.selectedEntries.filter { !$0.isDirectory }  // folder download is a later step
        guard !entries.isEmpty else {
            NSSound.beep()
            return
        }
        let openPanel = NSOpenPanel()
        openPanel.canChooseDirectories = true
        openPanel.canChooseFiles = false
        openPanel.canCreateDirectories = true
        openPanel.prompt = L("bvc.downloadHere", "Download Here")
        openPanel.message = String(
            format: L("bvc.chooseDownloadDest", "Choose where to save %d item(s) from %@"),
            entries.count, ctx.connection.host)
        openPanel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let dir = openPanel.url, let self else { return }
            var destinations = RemoteDownloadDestination(in: dir)
            let items = entries.compactMap { entry -> TransferQueueController.Item? in
                let remotePath = PaneController.joinRemote(ctx.path, entry.name)
                // A server-supplied listing name is untrusted: reduce it to a bare filename so a
                // hostile FTP/SFTP/WebDAV server can't smuggle "../" and write outside the chosen
                // folder. Skip a name that has no safe last component (e.g. "..").
                guard let local = destinations.reserve(for: entry.name) else { return nil }
                let (provider, progress) = Self.transferProvider(
                    ctx.connection.proto, size: entry.size, pane: pane)
                let publication = RemoteDownloadPublication(destination: local)
                return TransferQueueController.Item(
                    name: local.lastPathComponent, totalBytes: entry.size,
                    progressFile: publication.progressFile, progress: progress,
                    onFinish: Self.remoteActivity(
                        "download", sources: ["remote:\(remotePath)"], destination: local.path)
                ) {
                    try await publication.receive { staging in
                        try await provider.download(
                            ctx.connection, remotePath: remotePath, to: staging,
                            password: ctx.password)
                    }
                }
            }
            guard !self.fileOperationBusy else {
                self.activePane?.flashStatus(
                    L("flash.transferBusy", "A transfer is already running"), isError: true)
                return  // one transfer at a time
            }
            self.transferInFlight = true  // so Quit warns mid-transfer
            self.transferController.run(
                items,
                title: String(
                    format: L("bvc.downloadingFrom", "Downloading from %@"), ctx.connection.host),
                over: window
            ) { [weak self] failures, cancelled in
                self?.transferInFlight = false
                self?.reportTransfer(failures, cancelled: cancelled, verb: "download")
            }
        }
    }

    /// Upload local files dropped onto a remote pane to its current folder.
    func uploadFiles(
        _ urls: [URL], to connection: RemoteConnection, remotePath: String, password: String,
        pane: PaneController
    ) {
        guard let window = view.window else { return }
        let files = urls.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true
        }
        guard !files.isEmpty else {
            presentInfo(
                L("upload.foldersUnsupportedTitle", "Can’t upload folders yet"),
                L(
                    "upload.foldersUnsupportedBody",
                    "Uploading whole folders to a remote server isn’t supported yet. Select individual files to upload them."
                ))
            return
        }
        if files.count < urls.count {
            // A mixed drop: the folders were dropped silently. Say so, but still upload the files.
            presentInfo(
                L("upload.foldersSkippedTitle", "Folders skipped"),
                L(
                    "upload.foldersSkippedBody",
                    "Folder upload isn’t supported yet, so only the files in this drop will be uploaded."
                ))
        }
        let items = files.map { url -> TransferQueueController.Item in
            let dest = PaneController.joinRemote(remotePath, url.lastPathComponent)
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            let (provider, progress) = Self.transferProvider(
                connection.proto, size: size, pane: pane)
            return TransferQueueController.Item(
                name: url.lastPathComponent, totalBytes: size, progress: progress,
                onFinish: Self.remoteActivity(
                    "upload", sources: [url.path], destination: "remote:\(dest)")
            ) {
                let name = url.lastPathComponent
                try RemoteWritePolicy.requireName(name)
                let entries = try await provider.list(
                    connection, path: remotePath, password: password)
                try RemoteWritePolicy.requireVacancy(name, in: entries, protocol: connection.proto)
                try Task.checkCancellation()
                try await provider.upload(url, to: connection, remotePath: dest, password: password)
            }
        }
        guard !fileOperationBusy else {
            activePane?.flashStatus(
                L("flash.transferBusy", "A transfer is already running"), isError: true)
            return  // one transfer at a time
        }
        transferInFlight = true  // so Quit warns mid-transfer
        transferController.run(
            items, title: String(format: L("bvc.uploadingTo", "Uploading to %@"), connection.host),
            over: window
        ) { [weak self, weak pane] failures, cancelled in
            self?.transferInFlight = false
            pane?.refreshRemote()  // show the newly uploaded files
            self?.reportTransfer(failures, cancelled: cancelled, verb: "upload")
        }
    }

    /// A queue attempt owns its receipt, including retries. Capture paths only,
    /// never connection credentials or an error description supplied by a server.
    private static func remoteActivity(
        _ operation: String, sources: [String], destination: String
    ) -> (Error?, Bool) -> Void {
        { error, canceled in
            let failure = error.map { $0 as NSError }
            OperationLogger.shared.record(
                OperationRecord(
                    operation: operation, sources: sources, destination: destination,
                    outcome: canceled ? .canceled : failure == nil ? .ok : .failed,
                    error: failure.map { "\($0.domain) (\($0.code))" }))
        }
    }

    private static func transferProvider(
        _ proto: RemoteConnection.Proto, size: Int64, pane: PaneController
    ) -> (RemoteProvider, Progress?) {
        let progress = proto == .adb ? Progress(totalUnitCount: size) : nil
        return (pane.remoteProvider(for: proto, progress: progress), progress)
    }

    private static let sessionScratch: SessionScratch = {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        var base = temporary
        if PathemApp.isAutomationLaunch,
            let path = ProcessInfo.processInfo.environment["PATHEM_CONFIG_DIR"]
        {
            let candidate = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
            if candidate.pathComponents.count > temporary.pathComponents.count,
                candidate.pathComponents.starts(with: temporary.pathComponents)
            {
                base = candidate
            }
        }
        return SessionScratch(base: base)
    }()

    /// Each process owns a namespace. Never clean another process's editable downloads.
    private static var archiveTempDir: URL {
        sessionScratch.archives
    }

    /// Idempotent across windows. Previous and legacy namespaces are intentionally retained.
    static func prepareRemoteTemp() {
        do { try sessionScratch.prepare() } catch {
            NSLog(
                "Pathem: could not prepare this session's remote working directory: %@",
                error.localizedDescription)
        }
    }

    #if DEBUG
    static var debugRemoteScratchRoot: URL { sessionScratch.remote }
    #endif

    /// Extract an archive to a fresh temp folder and browse it as a folder.
    func browseArchive(_ archive: URL, in pane: PaneController, origin: URL) {
        let request = pane.beginContentRequest()
        Task { @MainActor [weak self, weak pane] in
            let scratch = Self.archiveTempDir.appendingPathComponent(
                UUID().uuidString, isDirectory: true)
            let mount = scratch.appendingPathComponent(
                (archive.lastPathComponent as NSString).deletingPathExtension)
            var mounted = false
            defer {
                if !mounted { try? FileManager.default.removeItem(at: scratch) }
            }
            do {
                #if DEBUG
                if let extractor = self?.debugArchiveExtractor {
                    try await extractor(archive, mount)
                } else {
                    try await Archiver.extract(archive, to: mount)
                }
                #else
                try await Archiver.extract(archive, to: mount)
                #endif
                guard let pane, pane.isContentRequestCurrent(request), pane.currentURL == origin
                else {
                    return
                }
                pane.mountArchive(archive: archive, mountRoot: mount, origin: origin)
                mounted = true
            } catch {
                guard let pane, pane.isContentRequestCurrent(request), pane.currentURL == origin
                else {
                    return
                }
                self?.reportArchiveError(L("archive.cantRead", "Couldn’t read the archive"), error)
            }
        }
    }

    /// Double-clicking a remote file: download it to a temp file and open it.
    func openRemoteFile(
        _ connection: RemoteConnection, remotePath: String, password: String, name: String,
        pane: PaneController
    ) {
        guard let window = view.window else { return }
        guard !fileOperationBusy else {
            pane.flashStatus(
                L("flash.transferBusy", "A transfer is already running"), isError: true)
            return
        }
        let local: URL
        do {
            local = try Self.sessionScratch.reserveRemoteOpen(named: name)
        } catch {
            reportTransfer([(name, error)], cancelled: false, verb: "download")
            return
        }
        let provider = pane.remoteProvider(for: connection.proto)
        let publication = RemoteDownloadPublication(destination: local)
        let item = TransferQueueController.Item(name: name) {
            try await publication.receive { staging in
                try await provider.download(
                    connection, remotePath: remotePath, to: staging, password: password)
            }
        }
        transferInFlight = true  // so Quit warns mid-transfer
        transferController.run(
            [item], title: String(format: L("bvc.opening", "Opening %@"), name), over: window
        ) { [weak self] failures, cancelled in
            self?.transferInFlight = false
            guard !cancelled else { return }
            if failures.isEmpty {
                NSWorkspace.shared.open(local)
            } else {
                self?.reportTransfer(failures, cancelled: false, verb: "download")
            }
        }
    }

    /// Avoid clobbering a local file: append " 2", " 3", … if the name is taken.
    func uniqueLocalURL(_ url: URL) -> URL {
        RemoteDownloadDestination.uniqueLocalURL(url)
    }

    func reportTransfer(_ failures: [(String, Error)], cancelled: Bool, verb: String) {
        guard !failures.isEmpty, let window = view.window else { return }  // success/cancel is silent
        let alert = NSAlert()
        alert.messageText =
            failures.count == 1 ? "A \(verb) failed" : "\(failures.count) \(verb)s failed"
        alert.informativeText = failures.prefix(8)
            .map { "\($0.0): \(Self.describeRemote($0.1))" }
            .joined(separator: "\n")
        alert.beginSheetModal(for: window, completionHandler: nil)
    }

    private static func describeRemote(_ error: Error) -> String {
        guard let error = error as? RemoteError else { return error.localizedDescription }
        switch error {
        case .unsupported(let message): return message
        case .curl(let code, let message):
            return message.isEmpty
                ? String(
                    format: L("bvc.connectionFailedCode", "The connection failed (code %d)"), code)
                : message
        case .curlMissing: return L("bvc.curlMissing", "curl was not found")
        case .sftp(let code, let message):
            return message.isEmpty
                ? String(
                    format: L("bvc.connectionFailedCode", "The connection failed (code %d)"), code)
                : message
        case .sftpMissing: return L("bvc.sftpMissing", "sftp was not found")
        case .device(let code, let message):
            return message.isEmpty
                ? String(
                    format: L("bvc.deviceFailedCode", "The device connection failed (code %d)"),
                    code) : message
        case .deviceState(let issue):
            switch issue {
            case .adbMissing:
                return L(
                    "device.androidAdbMissing",
                    "Install Android platform-tools (brew install android-platform-tools) and enable USB debugging."
                )
            case .unauthorized:
                return L(
                    "device.androidUnauthorized",
                    "Unlock the phone and allow USB debugging for this Mac.")
            case .offline:
                return L(
                    "device.androidOffline",
                    "The phone is offline. Unplug and reconnect the cable, then unlock the phone.")
            case .notFound:
                return L(
                    "device.androidNotFound",
                    "The Android device is no longer connected. Check the cable and USB debugging.")
            }
        case .deviceToolMissing(let tool):
            return String(
                format: L(
                    "bvc.deviceToolMissing",
                    "%@ is not installed. Install it to browse this device."), tool)
        }
    }
}
