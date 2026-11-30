import AppKit
import PathemEngine

/// The tag list the Tags menus offer. The browser keeps it in step with `Preferences.tagList`
/// (menus are built far from the preferences, so they read it from here).
@MainActor
enum TagListStore {
    static var list = LabelSet.default
}

/// The name + color sheet used for "New Tag…" and for editing an entry in Settings > Labels.
@MainActor
enum TagEditorDialog {
    @MainActor struct Controls {
        let alert: NSAlert
        let name: NSTextField
        let color: NSPopUpButton

        /// The edited tag, or nil when the name is not a valid tag name.
        var result: FileLabel? {
            guard let clean = TagName.normalized(name.stringValue) else { return nil }
            let index = color.indexOfSelectedItem
            let colors = FileTag.Color.displayOrder + [.none]
            return FileLabel(name: clean, color: colors[min(max(index, 0), colors.count - 1)])
        }
    }

    static func make(title: String, name: String, color: FileTag.Color) -> Controls {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: L("common.ok", "OK"))
        alert.addButton(withTitle: L("common.cancel", "Cancel"))
        let field = NSTextField(string: name)
        field.setAccessibilityIdentifier("pathem.tagDialog.name")
        field.translatesAutoresizingMaskIntoConstraints = false
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.setAccessibilityIdentifier("pathem.tagDialog.color")
        let colors = FileTag.Color.displayOrder + [.none]
        for entry in colors {
            popup.addItem(withTitle: TagColors.label(entry))
            popup.lastItem?.image = TagColors.dot(entry)
        }
        popup.selectItem(at: colors.firstIndex(of: color) ?? colors.count - 1)
        popup.translatesAutoresizingMaskIntoConstraints = false
        let nameRow = row(L("tags.dialog.nameLabel", "Name:"), field)
        let colorRow = row(L("tags.dialog.colorLabel", "Color:"), popup)
        let stack = NSStackView(views: [nameRow, colorRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 62)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = field
        return Controls(alert: alert, name: field, color: popup)
    }

    private static func row(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 56).isActive = true
        control.widthAnchor.constraint(equalToConstant: 240).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    /// The localized, honest account of a Spotlight rewrite: what was changed, what was not.
    static func message(for report: TagRewriter.Report, tag: String) -> String {
        if report.indexUnavailableReason != nil {
            return String(
                format: L(
                    "tags.report.unavailable",
                    "Spotlight can’t be searched right now, so files that already carry the tag “%@” were not changed. Your tag list was updated."
                ), tag)
        }
        var text = String(
            format: L(
                "tags.report.done",
                "Tag “%@”: %d file(s) updated that Spotlight found. Files Spotlight has not indexed are not included."
            ), tag, report.updated)
        if !report.failed.isEmpty {
            text +=
                "\n"
                + String(
                    format: L("tags.report.failed", "%d file(s) could not be written."),
                    report.failed.count)
        }
        return text
    }

    static func present(_ report: TagRewriter.Report, tag: String, over window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = L("tags.report.title", "Tag Update")
        alert.informativeText = message(for: report, tag: tag)
        alert.alertStyle = report.isComplete ? .informational : .warning
        alert.addButton(withTitle: L("common.ok", "OK"))
        if let window { alert.beginSheetModal(for: window) { _ in } } else { alert.runModal() }
    }
}

/// The editable tag list in Settings > Labels: add, edit (rename / recolor) and remove. Editing
/// or removing an entry also rewrites the files that already carry the tag, through Spotlight,
/// and says plainly when it could not.
@MainActor
final class TagListEditorController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSView()
    private let table = NSTableView()
    private var list: LabelSet
    private let index: TagIndex
    var onChange: ((LabelSet) -> Void)?

    #if DEBUG
    /// Verification harness only: replaces the Spotlight lookup (for the unavailable-index path).
    nonisolated(unsafe) static var debugIndexOverride: TagIndex?
    #endif

    init(list: LabelSet, index: TagIndex? = nil) {
        self.list = list
        #if DEBUG
        self.index = index ?? Self.debugIndexOverride ?? SpotlightTagIndex()
        #else
        self.index = index ?? SpotlightTagIndex()
        #endif
        super.init()
        build()
    }

    private func build() {
        let column = NSTableColumn(identifier: .init("tag"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 22
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(editSelected)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let heading = NSTextField(labelWithString: L("tags.settings.title", "Tags"))
        heading.font = .boldSystemFont(ofSize: 13)
        let hint = NSTextField(
            wrappingLabelWithString: L(
                "tags.settings.hint",
                "The tags offered in the Tags menus. Renaming, recoloring or removing a tag also changes the files that already carry it, found through Spotlight."
            ))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 390
        view.setAccessibilityIdentifier("pathem.tagListEditor")
        table.setAccessibilityIdentifier("pathem.tagListTable")
        let addButton = button(L("common.add", "Add"), #selector(addTag))
        addButton.setAccessibilityIdentifier("pathem.tagList.add")
        let editButton = button(L("conn.editButton", "Edit"), #selector(editSelected))
        editButton.setAccessibilityIdentifier("pathem.tagList.edit")
        let removeButton = button(L("common.remove", "Remove"), #selector(removeSelected))
        removeButton.setAccessibilityIdentifier("pathem.tagList.remove")
        let bar = NSStackView(views: [addButton, editButton, removeButton])
        bar.orientation = .horizontal
        bar.spacing = 8
        for part in [heading, hint, scroll, bar] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: view.topAnchor),
            heading.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hint.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 4),
            hint.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 160),
            bar.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    private func commit() {
        table.reloadData()
        TagListStore.list = list
        onChange?(list)
    }

    // MARK: Actions

    @objc private func addTag() {
        present(title: L("tags.dialog.newTitle", "New Tag"), name: "", color: .none) {
            [weak self] edited in
            self?.list.upsert(edited)
            self?.commit()
        }
    }

    @objc private func editSelected() {
        let row = table.selectedRow
        guard list.labels.indices.contains(row) else { return }
        let old = list.labels[row]
        present(title: L("tags.dialog.editTitle", "Edit Tag"), name: old.name, color: old.color) {
            [weak self] edited in
            guard let self else { return }
            let renamed = edited.name != old.name
            if renamed, !self.list.rename(old.name, to: edited.name) {
                NSSound.beep()
                return
            }
            self.list.upsert(FileLabel(name: edited.name, color: edited.color))
            self.commit()
            if renamed || edited.color != old.color {
                self.rewrite(old.name, shown: edited.name) {
                    renamed
                        ? TagRewriter.rename(
                            old.name, to: edited.name, color: edited.color, index: $0)
                        : TagRewriter.recolor(old.name, to: edited.color, index: $0)
                }
            }
        }
    }

    @objc private func removeSelected() {
        let row = table.selectedRow
        guard list.labels.indices.contains(row) else { return }
        let old = list.labels[row]
        list.remove(named: old.name)
        commit()
        rewrite(old.name, shown: old.name) { TagRewriter.delete(old.name, index: $0) }
    }

    /// Run the Spotlight rewrite off the main thread, then tell the user exactly what happened.
    private func rewrite(
        _ name: String, shown: String, _ work: @escaping @Sendable (TagIndex) -> TagRewriter.Report
    ) {
        let index = self.index
        Task { [weak self] in
            let report = await Task.detached { work(index) }.value
            TagEditorDialog.present(report, tag: shown, over: self?.view.window)
        }
    }

    private func present(
        title: String, name: String, color: FileTag.Color, completion: @escaping (FileLabel) -> Void
    ) {
        guard let host = view.window else { return }
        let controls = TagEditorDialog.make(title: title, name: name, color: color)
        controls.alert.beginSheetModal(for: host) { response in
            guard response == .alertFirstButtonReturn else { return }
            guard let edited = MainActor.assumeIsolated({ controls.result }) else {
                NSSound.beep()
                return
            }
            completion(edited)
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { list.labels.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
    {
        guard list.labels.indices.contains(row) else { return nil }
        let label = list.labels[row]
        let cell = NSTableCellView()
        let text = NSTextField(labelWithString: label.name)
        let icon = NSImageView(image: TagColors.dot(label.color))
        for part in [icon, text] {
            part.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(part)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
        ])
        return cell
    }
}

extension BrowserViewController {
    /// "New Tag…": ask for a free-form name and color, apply it to the selection, and keep it in
    /// the tag list so it is offered next time.
    func newTagForSelection() {
        guard canTagSelection, let window = view.window else { return }
        let controls = TagEditorDialog.make(
            title: L("tags.dialog.newTitle", "New Tag"), name: "", color: .none)
        controls.alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            guard let tag = MainActor.assumeIsolated({ controls.result }) else {
                self.presentInfo(
                    L("tags.dialog.newTitle", "New Tag"),
                    L(
                        "tags.dialog.invalidName",
                        "A tag name can’t be empty or contain a line break."))
                return
            }
            self.activePane?.applyTag(tag.tag)
            self.prefs.tagList.upsert(tag)
            self.saveConfig(self.prefs, to: Self.preferencesURL)
        }
    }

    /// A "Remove Tag" menu item carries the tag name in `representedObject`.
    @objc func removeTagFromMenu(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else {
            NSSound.beep()
            return
        }
        activePane?.removeTag(named: name)
    }
}

/// Keeps the File > Label menu in step with the tag list (the application menu is built once).
@MainActor
final class LabelMenuRefresher: NSObject, NSMenuDelegate {
    static let shared = LabelMenuRefresher()

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.representedObject is FileLabel { menu.removeItem(item) }
        for (offset, label) in TagListStore.list.labels.enumerated() {
            let entry = NSMenuItem(
                title: label.name,
                action: #selector(BrowserViewController.applyLabelFromMenu(_:)), keyEquivalent: "")
            entry.representedObject = label
            entry.image = TagColors.dot(label.color, diameter: 12)
            menu.insertItem(entry, at: offset)
        }
    }
}
