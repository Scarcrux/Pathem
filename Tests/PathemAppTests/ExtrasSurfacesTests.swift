import AppKit
import PathemEngine
import Testing

@testable import Pathem

@MainActor
@Suite(.serialized)
struct ExtrasSurfacesTests {
    @Test func approvedFilePlacementReachesTheRealContextMenu() {
        let controller = FileContextMenuController()
        controller.selectedURLs = { [URL(fileURLWithPath: "/tmp/pathem-extras-test.txt")] }
        let command = ExtensionManifest.Command(
            id: "markdown", title: "Copy as Markdown Links", handler: "markdown")
        let placement = ExtensionManifest.MenuItem(command: command.id, menu: "file")
        defer { ExtrasContributions.update(nil) }

        ExtrasContributions.update(nil, .init(.init(commands: [command], menuItems: [placement])))
        controller.menuNeedsUpdate(controller.menu)
        #expect(controller.menu.items.contains { $0.title == command.title })

        // Planted omission uses the same menu update path and must remove the item.
        ExtrasContributions.update(nil, .init(.init(commands: [command])))
        controller.menuNeedsUpdate(controller.menu)
        #expect(!controller.menu.items.contains { $0.title == command.title })
    }

    @Test func extrasColumnsAreOptionalDisplayOnlyAndStartUnavailable() throws {
        let list = FileListController()
        defer { ExtrasContributions.update(nil) }
        ExtrasContributions.update(
            nil,
            .init(
                .init(columns: [
                    .init(id: "sha256", title: "SHA-256", handler: "sha256")
                ])))
        let id = NSUserInterfaceItemIdentifier("extras.sha256")
        let column = try #require(list.tableView.tableColumn(withIdentifier: id))
        #expect(column.isHidden)
        #expect(column.sortDescriptorPrototype == nil)
        list.setEntries([
            FileEntry(name: "unavailable", isDirectory: true, size: 0, modificationDate: nil)
        ])
        #expect(list.debugColumnText(id.rawValue, entryName: "unavailable") == "—")

        ExtrasContributions.update(nil)
        #expect(list.tableView.tableColumn(withIdentifier: id) == nil)
    }
}
