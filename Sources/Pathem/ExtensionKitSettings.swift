import AppKit
import ExtensionKit
import PathemEngine

@MainActor
enum ExtensionKitStatus {
    static let changed = Notification.Name("PathemExtensionKitStatusChanged")
    private(set) static var entries: [String: String] = [:]
    private(set) static var discoveryFailure: String?

    static func observe(_ names: [String]) {
        discoveryFailure = nil
        entries = Dictionary(
            names.map { ($0, L("ext.checking", "Checking connection…")) },
            uniquingKeysWith: { first, _ in first })
        publish()
    }

    static func report(_ name: String, detail: String) {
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
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func manageExtensions() {
        guard let presenter = window?.contentViewController else { return }
        let browser = EXAppExtensionBrowserViewController()
        browser.preferredContentSize = NSSize(width: 560, height: 420)
        presenter.presentAsSheet(browser)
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
                addStatus(id + " · " + detail)
            }
        }
    }

    private func addStatus(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.preferredMaxLayoutWidth = 380
        report.addArrangedSubview(label)
    }
}
