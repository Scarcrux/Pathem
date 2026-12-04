import AppKit
import ExtensionFoundation
import PathemEngine

@MainActor
enum ExtrasContributions {
    static let changed = Notification.Name("PathemExtrasContributionsChanged")
    static private(set) var identity: AppExtensionIdentity?
    static private(set) var columns: [ExtensionManifest.Column] = []
    static private(set) var menuCommands: [ExtensionManifest.Command] = []

    static func update(
        _ identity: AppExtensionIdentity?,
        _ contributions: ExtensionKitProtocol.Contributions = .init()
    ) {
        let columns = contributions.columns.filter {
            ["sha256", "dimensions"].contains($0.handler)
        }
        let commandIDs = Set(contributions.menuItems.filter { $0.menu == "file" }.map(\.command))
        let commands = contributions.commands.filter {
            commandIDs.contains($0.id) && ["markdown", "dimensions", "editor"].contains($0.handler)
        }
        guard self.identity != identity || self.columns != columns || menuCommands != commands
        else { return }
        self.identity = identity
        self.columns = columns
        menuCommands = commands
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func clearIfFileTools(_ identity: AppExtensionIdentity) {
        if identity.bundleIdentifier == ExtensionKitHost.fileToolsID { update(nil) }
    }

    static func identifier(_ handler: String) -> String { "extras." + handler }
}

@MainActor
final class ExtrasColumns {
    private var task: Task<Void, Never>?
    private var values: [String: [String: String]] = [:]
    static let fileLimit: Int64 = 16 * 1024 * 1024

    func value(handler: String, name: String) -> String { values[handler]?[name] ?? "—" }

    deinit { task?.cancel() }

    func clear() {
        task?.cancel()
        task = nil
        values.removeAll()
    }

    func refresh(
        folder: URL?, entries: [FileEntry], handlers: [String],
        redraw: @escaping @MainActor () -> Void
    ) {
        clear()
        redraw()
        guard let folder, let identity = ExtrasContributions.identity, !handlers.isEmpty else {
            return
        }
        task = Task { [weak self] in
            let eligible = entries.filter {
                !$0.isDirectory && !$0.isDataless && $0.location == nil && $0.size <= Self.fileLimit
            }
            for handler in handlers {
                for start in stride(
                    from: 0, to: eligible.count, by: ExtensionKitProtocol.maximumColumnBatch)
                {
                    guard !Task.isCancelled else { return }
                    let files = eligible[
                        start..<min(start + ExtensionKitProtocol.maximumColumnBatch, eligible.count)
                    ]
                    let urls = files.map {
                        folder.appendingPathComponent($0.name, isDirectory: false)
                    }
                    guard
                        let result = try? await ExtensionKitHost.fileToolsColumn(
                            handler, on: identity, urls: urls)
                    else { return }
                    guard !Task.isCancelled else { return }
                    guard let self else { return }
                    for (file, value) in zip(files, result) {
                        if let text = value.stringValue {
                            values[handler, default: [:]][file.name] = text
                        }
                    }
                    redraw()
                }
            }
        }
    }
}
