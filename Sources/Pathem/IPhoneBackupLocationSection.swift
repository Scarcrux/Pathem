import AppKit
import PathemEngine

/// The Integrations-pane control for where Finder's iPhone backups live. All the safety logic is
/// `MobileSyncBackupLocation`; this view picks the folder, runs it off the main thread, and
/// explains the state and any refusal in plain words.
@MainActor
final class IPhoneBackupLocationSection: NSObject {
    let view = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let chooseButton = NSButton(title: "", target: nil, action: nil)
    private let restoreButton = NSButton(title: "", target: nil, action: nil)
    private let cancelButton = NSButton(title: "", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let cancelFlag = CancelFlag()
    private let root: URL

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func set(_ on: Bool) {
            lock.lock()
            value = on
            lock.unlock()
        }
    }

    init(root: URL = MobileSyncBackupLocation.defaultRoot) {
        self.root = root
        super.init()
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.preferredMaxLayoutWidth = 380
        chooseButton.title = L("settings.iphoneBackups.choose", "Choose Folder…")
        restoreButton.title = L("settings.iphoneBackups.restore", "Restore Default Location")
        cancelButton.title = L("common.cancel", "Cancel")
        for button in [chooseButton, restoreButton, cancelButton] {
            button.bezelStyle = .rounded
            button.target = self
        }
        chooseButton.action = #selector(choose)
        restoreButton.action = #selector(restore)
        cancelButton.action = #selector(cancel)
        cancelButton.isHidden = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let buttons = NSStackView(views: [chooseButton, restoreButton, spinner, cancelButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 6
        view.addArrangedSubview(buttons)
        view.addArrangedSubview(status)
        refresh()
    }

    private var manager: MobileSyncBackupLocation { MobileSyncBackupLocation(root: root) }

    func refresh(message: String? = nil) {
        switch manager.state() {
        case .defaultLocation:
            status.stringValue =
                message
                ?? L("settings.iphoneBackups.default", "Backups are in the default location.")
            restoreButton.isEnabled = false
        case .relocated(let target, let available):
            status.stringValue =
                message
                ?? (available
                    ? String(
                        format: L("settings.iphoneBackups.relocated", "Backups are stored in %@."),
                        target.path)
                    : String(
                        format: L(
                            "settings.iphoneBackups.unmounted",
                            "The folder %@ is not available. Connect its drive, or restore the default location once it is back."
                        ), target.path))
            restoreButton.isEnabled = available
        }
        chooseButton.isEnabled = !isBusy
        if isBusy { restoreButton.isEnabled = false }
    }

    private var isBusy = false

    @objc private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = L(
            "settings.iphoneBackups.panel", "Choose an empty folder for iPhone backups.")
        panel.prompt = L("settings.iphoneBackups.panelPrompt", "Move Backups Here")
        guard panel.runModal() == .OK, let target = panel.url else { return }
        run { try $0.move(to: target, cancelled: $1) }
    }

    @objc private func restore() { run { try $0.restoreDefault(cancelled: $1) } }

    @objc private func cancel() { cancelFlag.set(true) }

    private func run(
        _ work: @escaping @Sendable (MobileSyncBackupLocation, () -> Bool) throws -> Void
    ) {
        guard !isBusy else { return }
        isBusy = true
        cancelFlag.set(false)
        cancelButton.isHidden = false
        spinner.startAnimation(nil)
        refresh(
            message: L(
                "settings.iphoneBackups.working",
                "Copying and verifying backups. This can take a while."))
        let location = manager
        let flag = cancelFlag
        Task.detached {
            let outcome: Result<Void, Error> = Result { try work(location) { flag.isSet } }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isBusy = false
                self.cancelButton.isHidden = true
                self.spinner.stopAnimation(nil)
                switch outcome {
                case .success: self.refresh()
                case .failure(let error): self.refresh(message: Self.explain(error))
                }
            }
        }
    }

    static func explain(_ error: Error) -> String {
        guard let failure = error as? MobileSyncBackupLocation.Failure else {
            return error.localizedDescription
        }
        switch failure {
        case .backupRunning:
            return L(
                "settings.iphoneBackups.running",
                "A backup or sync looks active. Let it finish, then try again.")
        case .alreadyRelocated:
            return L(
                "settings.iphoneBackups.already",
                "Backups were already moved. Restore the default location first.")
        case .notRelocated:
            return L(
                "settings.iphoneBackups.notMoved", "Backups are already in the default location.")
        case .rootMissing:
            return L("settings.iphoneBackups.none", "There are no iPhone backups to move yet.")
        case .targetUnavailable:
            return L(
                "settings.iphoneBackups.targetGone",
                "That folder is not available. Check that the drive is connected. Nothing was changed."
            )
        case .targetNotEmpty:
            return L(
                "settings.iphoneBackups.notEmpty",
                "Choose an empty folder. Nothing was changed.")
        case .targetInsideSource:
            return L(
                "settings.iphoneBackups.inside",
                "Choose a folder outside the backup folder. Nothing was changed.")
        case .insufficientSpace(let needed, let available):
            return String(
                format: L(
                    "settings.iphoneBackups.space",
                    "Not enough free space there: %1$@ needed, %2$@ available. Nothing was changed."
                ),
                ByteCountFormatter.string(fromByteCount: needed, countStyle: .file),
                ByteCountFormatter.string(fromByteCount: available, countStyle: .file))
        case .verificationFailed:
            return L(
                "settings.iphoneBackups.verify",
                "The copy did not match the originals. Nothing was changed.")
        case .cancelled:
            return L("settings.iphoneBackups.canceled", "Canceled. Nothing was changed.")
        case .io(let detail):
            return String(
                format: L(
                    "settings.iphoneBackups.io", "Could not finish: %@ Your backups are untouched."),
                detail)
        }
    }
}
