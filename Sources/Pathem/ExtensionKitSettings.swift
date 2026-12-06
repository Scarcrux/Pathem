import AppKit
import ExtensionKit
import PathemEngine

@MainActor
enum ExtensionKitStatus {
    static let changed = Notification.Name("PathemExtensionKitStatusChanged")
    static let policyChanged = Notification.Name("PathemExtensionPolicyChanged")
    private(set) static var entries: [String: String] = [:]
    private(set) static var discoveryFailure: String?
    private(set) static var candidateTeams: [String: String] = [:]

    static func observe(_ names: [String]) {
        discoveryFailure = nil
        candidateTeams = [:]
        entries = Dictionary(
            names.map { ($0, L("ext.checking", "Checking connection…")) },
            uniquingKeysWith: { first, _ in first })
        publish()
    }

    static func report(_ name: String, detail: String, candidateTeam: String? = nil) {
        candidateTeams[name] = candidateTeam
        entries[name] = detail
        publish()
    }

    static func failDiscovery(_ detail: String) {
        discoveryFailure = detail
        publish()
    }

    private static func publish() {
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

@MainActor
final class ExtensionKitSettings: NSStackView {
    private let report = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        let master = NSButton(
            checkboxWithTitle: L("ext.master", "Use extensions"), target: self,
            action: #selector(toggleMaster(_:)))
        master.state = AppExtensions.enabled ? .on : .off
        addArrangedSubview(master)
        let manage = NSButton(
            title: L("ext.manageSystem", "Manage System Extensions…"), target: self,
            action: #selector(manageExtensions))
        manage.bezelStyle = .rounded
        addArrangedSubview(manage)
        report.orientation = .vertical
        report.alignment = .leading
        addArrangedSubview(report)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh), name: ExtensionKitStatus.changed, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(containmentChanged), name: ExtensionPolicy.containmentChanged,
            object: nil)
        refresh()
    }

    @objc private nonisolated func containmentChanged() {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    required init?(coder: NSCoder) { nil }

    @objc private func toggleMaster(_ sender: NSButton) {
        AppExtensions.setEnabled(sender.state == .on)
        NotificationCenter.default.post(name: ExtensionKitStatus.policyChanged, object: nil)
    }

    @objc private func policyAction(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        switch ExtensionPolicy.shared.decide(id) {
        case .needsApproval:
            guard AppExtensions.enabled, let team = ExtensionKitStatus.candidateTeams[id] else {
                return
            }
            ExtensionPolicy.shared.approve(id, signingTeam: team)
        case .disabled: ExtensionPolicy.shared.reenable(id)
        case .connect:
            if ExtensionPolicy.requirement(for: id) == nil { ExtensionPolicy.shared.revoke(id) }
        }
        NotificationCenter.default.post(name: ExtensionKitStatus.policyChanged, object: nil)
    }

    @objc private func manageExtensions() {
        guard let presenter = window?.contentViewController else { return }
        presenter.presentAsSheet(ExtensionKitBrowserSheet())
    }

    @objc private func refresh() {
        for view in report.arrangedSubviews {
            report.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if let failure = ExtensionKitStatus.discoveryFailure {
            addStatus(L("ext.failed", "Extension error") + ": " + failure)
        }
        for id in ExtensionKitStatus.entries.keys.sorted() {
            if let detail = ExtensionKitStatus.entries[id] {
                let reason = ExtensionPolicy.shared.disabledReason(id)
                addStatus(id + " · " + (reason ?? detail))
                addPolicyButton(for: id)
            }
        }
    }

    private func addPolicyButton(for id: String) {
        let title: String
        switch ExtensionPolicy.shared.decide(id) {
        case .needsApproval:
            guard let team = ExtensionKitStatus.candidateTeams[id] else { return }
            // The embedded Settings pane can narrow enough to truncate the button title.
            // Keep the signer visible on its own line before the approval control.
            addStatus(team)
            title = L("ext.approve", "Approve third-party extension")
        case .disabled: title = L("ext.reenable", "Turn back on")
        case .connect:
            guard ExtensionPolicy.requirement(for: id) == nil else { return }
            title = L("ext.revoke", "Revoke approval")
        }
        let button = NSButton(title: title, target: self, action: #selector(policyAction(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(id)
        button.bezelStyle = .rounded
        report.addArrangedSubview(button)
    }

    private func addStatus(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.preferredMaxLayoutWidth = 380
        report.addArrangedSubview(label)
    }
}

@MainActor
final class ExtensionKitBrowserSheet: NSViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 560, height: 480)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let browser = EXAppExtensionBrowserViewController()
        addChild(browser)

        let done = NSButton(
            title: L("common.done", "Done"), target: self, action: #selector(closeSheet))
        done.bezelStyle = .rounded
        done.keyEquivalent = "\u{1b}"

        let content = NSView()
        view = content
        let browserView = browser.view
        browserView.translatesAutoresizingMaskIntoConstraints = false
        done.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(browserView)
        content.addSubview(done)

        NSLayoutConstraint.activate([
            browserView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            browserView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            browserView.topAnchor.constraint(equalTo: content.topAnchor),
            done.topAnchor.constraint(equalTo: browserView.bottomAnchor, constant: 12),
            done.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            done.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
    }

    @objc private func closeSheet() {
        presentingViewController?.dismiss(self)
    }
}
