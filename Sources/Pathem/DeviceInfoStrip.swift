import AppKit
import PathemEngine

/// The header on an iPhone's device page: name and model, iOS version, storage, battery, and an
/// Open in Finder button. The details come from lockdown through the `pathem-afc` helper; any
/// field the device withholds (locked, not trusting yet) is simply left out.
@MainActor
final class DeviceInfoStrip: NSStackView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let finderHint = NSTextField(labelWithString: "")
    private let finderButton = NSButton(title: "", target: nil, action: nil)
    private var task: Task<Void, Never>?
    private(set) var udid: String?
    private var shownName = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        orientation = .horizontal
        alignment = .centerY
        spacing = 10
        edgeInsets = NSEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        finderHint.font = .systemFont(ofSize: 11)
        finderHint.textColor = .secondaryLabelColor
        finderHint.isHidden = true
        for label in [titleLabel, detailLabel, finderHint] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        }
        let text = NSStackView(views: [titleLabel, detailLabel, finderHint])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        finderButton.title = L("device.header.openInFinder", "Open in Finder")
        finderButton.bezelStyle = .rounded
        finderButton.controlSize = .small
        finderButton.target = self
        finderButton.action = #selector(openInFinder)
        finderButton.setContentHuggingPriority(.required, for: .horizontal)
        addArrangedSubview(text)
        addArrangedSubview(finderButton)
        isHidden = true
    }

    /// Show the header for `udid` (nil hides it). Re-entering the same device keeps what is shown.
    func show(udid: String?, fallbackName: String) {
        guard udid != self.udid else { return }
        task?.cancel()
        self.udid = udid
        finderHint.isHidden = true
        guard let udid else {
            isHidden = true
            return
        }
        shownName = fallbackName
        titleLabel.stringValue = fallbackName
        detailLabel.stringValue = ""
        isHidden = false
        task = Task { [weak self] in
            let info = await AFCProvider.deviceInfo(udid: udid)
            guard !Task.isCancelled, let self, self.udid == udid else { return }
            self.apply(info)
        }
    }

    private func apply(_ info: IOSDeviceInfo?) {
        guard let info else {
            detailLabel.stringValue = L(
                "device.header.unavailable",
                "Device details unavailable. Unlock the phone and keep it connected.")
            return
        }
        shownName = info.name ?? shownName
        titleLabel.stringValue = Self.title(for: info, fallback: shownName)
        detailLabel.stringValue = Self.detail(for: info)
    }

    static func title(for info: IOSDeviceInfo, fallback: String) -> String {
        let name = info.name ?? fallback
        guard let model = info.marketingName ?? info.productType, model != name else { return name }
        return "\(name)  \(model)"
    }

    static func detail(for info: IOSDeviceInfo) -> String {
        var parts: [String] = []
        if let version = info.productVersion {
            parts.append(String(format: L("device.header.ios", "iOS %@"), version))
        }
        if let capacity = info.capacityBytes {
            let total = ByteCountFormatter.string(fromByteCount: capacity, countStyle: .file)
            if let free = info.freeBytes {
                parts.append(
                    String(
                        format: L("device.header.storage", "%1$@ free of %2$@"),
                        ByteCountFormatter.string(fromByteCount: free, countStyle: .file), total))
            } else {
                parts.append(total)
            }
        }
        if let level = info.batteryPercent {
            parts.append(
                info.isCharging == true
                    ? String(
                        format: L("device.header.batteryCharging", "Battery %d%%, charging"), level)
                    : String(format: L("device.header.battery", "Battery %d%%"), level))
        }
        return parts.joined(separator: "  ·  ")
    }

    /// There is no public API or URL scheme that opens Finder on a particular device, so open
    /// Finder and say what to click. Finder lists the phone in its sidebar under Locations.
    @objc private func openInFinder() {
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        NSWorkspace.shared.openApplication(
            at: finder, configuration: NSWorkspace.OpenConfiguration())
        finderHint.stringValue = String(
            format: L("device.header.finderHint", "Finder is open. Select %@ in its sidebar."),
            shownName.isEmpty ? L("bvc.iphoneFallback", "iPhone") : shownName)
        finderHint.isHidden = false
    }
}
