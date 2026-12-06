#if DEBUG
import AppKit
import CryptoKit
import ExtensionFoundation
import PathemEngine

/// VM-only sample of actual companion values reaching the List cell renderer.
@MainActor
enum ExtrasListAcceptanceProbe {
    enum Failure: LocalizedError {
        case expected(String)

        var errorDescription: String? {
            switch self {
            case .expected(let check): return "Extras List: \(check)"
            }
        }
    }

    static func run(in fixtures: URL) async throws {
        try require(
            ExtrasContributions.identity?.bundleIdentifier == ExtensionKitHost.fileToolsID,
            "File Tools identity was not provided")
        let textName = "sha256.txt"
        let imageName = "dimensions-3x2.png"
        let unavailableName = "unavailable-link"
        let hashColumn = ExtrasContributions.identifier("sha256")
        let dimensionsColumn = ExtrasContributions.identifier("dimensions")
        let abcHash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let imageHash = try digest(Data(contentsOf: fixtures.appendingPathComponent(imageName)))
        let names = [textName, unavailableName, imageName]
        let list = FileListController()
        list.directoryURL = fixtures
        list.setEntries(names.map { entry(named: $0, in: fixtures) })

        for identifier in [hashColumn, dimensionsColumn] {
            guard let column = list.tableView.tableColumn(withIdentifier: .init(identifier)),
                let item = list.tableView.headerView?.menu?.items.first(where: {
                    ($0.representedObject as? String) == identifier
                }), let action = item.action
            else { throw Failure.expected("missing header menu item for \(identifier)") }
            try require(column.isHidden, "\(identifier) should start hidden")
            try require(column.sortDescriptorPrototype == nil, "\(identifier) should not sort")
            try require(
                NSApp.sendAction(action, to: item.target, from: item) && !column.isHidden,
                "header menu did not show \(identifier)")
        }

        try await waitFor("signed file results did not reach the expected rows") {
            list.debugColumnText(hashColumn, entryName: textName) == abcHash
                && list.debugColumnText(hashColumn, entryName: imageName) == imageHash
                && list.debugColumnText(dimensionsColumn, entryName: imageName) == "3 × 2"
        }
        for identifier in [hashColumn, dimensionsColumn] {
            try require(
                list.debugColumnText(identifier, entryName: unavailableName) == "—",
                "symlink row should stay unavailable in \(identifier)")
        }
        try require(list.entries.map(\.name) == names, "contributed columns changed row order")
        print(
            "EXTKIT EXTRAS LIST: signed hash/dimensions reach their rows, symlink stays unavailable"
        )

        let nextFolder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "pathem-extras-list-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: nextFolder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: nextFolder) }
        let nextContent = Data("different contents in the next folder".utf8)
        try nextContent.write(to: nextFolder.appendingPathComponent(textName))
        list.directoryURL = nextFolder
        try require(
            list.debugColumnText(hashColumn, entryName: textName) == "—",
            "changing folders retained the old hash for a same-name row")
        list.setEntries([entry(named: textName, in: nextFolder)])
        try await waitFor("new folder hash did not reach the same-name row") {
            list.debugColumnText(hashColumn, entryName: textName) == digest(nextContent)
        }
        print("EXTKIT EXTRAS LIST: folder switch cleared stale values and loaded the new hash")
    }

    private static func require(_ passed: Bool, _ check: String) throws {
        guard passed else { throw Failure.expected(check) }
    }

    private static func waitFor(_ check: String, until ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(12)
        while !ready() {
            try require(clock.now < deadline, check)
            try await clock.sleep(for: .milliseconds(25))
        }
    }

    private static func entry(named name: String, in folder: URL) -> FileEntry {
        let info = FileEntry(contentsOf: folder.appendingPathComponent(name))
        // Listing entries resolve against directoryURL, not a search-result location.
        return FileEntry(
            name: name, isDirectory: info.isDirectory, size: info.size,
            modificationDate: info.modificationDate)
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
