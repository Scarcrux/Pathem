import AppKit
import ExtensionFoundation
import OSLog
import PathemEngine

private let extensionKitLog = Logger(subsystem: "com.scarcrux.pathem", category: "ExtensionKit")

@MainActor
extension BrowserViewController {
    func startExtensionKitDiscovery() {
        if !observesExtensionKitPolicy {
            observesExtensionKitPolicy = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(extensionKitPolicyChanged),
                name: ExtensionKitStatus.policyChanged, object: nil)
        }
        extensionKitDiscovery?.cancel()
        extensionKitDiscovery = nil
        removeExtensionKitCommands()
        guard AppExtensions.enabled else {
            ExtrasContributions.update(nil)
            return
        }
        extensionKitDiscovery = Task { [weak self] in
            do {
                for await identities in try ExtensionKitHost.enabledExtensions() {
                    guard !Task.isCancelled, self != nil else { return }
                    self?.removeExtensionKitCommands()
                    ExtensionKitStatus.observe(identities.map(\.bundleIdentifier))
                    if !identities.contains(where: {
                        $0.bundleIdentifier == ExtensionKitHost.fileToolsID
                    }) {
                        ExtrasContributions.update(nil)
                    }
                    for identity in identities {
                        let policy = ExtensionPolicy.shared
                        let requirement: String?
                        switch policy.decide(identity.bundleIdentifier) {
                        case .connect(let pinned): requirement = pinned
                        case .needsApproval:
                            ExtrasContributions.clearIfFileTools(identity)
                            do {
                                let team = try await ExtensionKitHost.discoverSigningTeam(
                                    for: identity)
                                guard !Task.isCancelled else { return }
                                ExtensionKitStatus.report(
                                    identity.bundleIdentifier,
                                    detail: L(
                                        "ext.needsApproval",
                                        "Not connected: approve this third-party extension to use it"
                                    ),
                                    candidateTeam: team)
                            } catch {
                                guard !Task.isCancelled else { return }
                                ExtensionKitStatus.report(
                                    identity.bundleIdentifier,
                                    detail: L("ext.failed", "Extension error") + ": "
                                        + String(describing: error))
                            }
                            continue
                        case .disabled(let reason):
                            ExtrasContributions.clearIfFileTools(identity)
                            ExtensionKitStatus.report(
                                identity.bundleIdentifier,
                                detail: L("ext.disabled", "Turned off") + ": " + reason)
                            continue
                        }
                        do {
                            let reply = try await ExtensionKitHost.invoke(
                                .init(.hello), on: identity, requirement: requirement)
                            guard !Task.isCancelled, let self else { return }
                            switch reply.result {
                            case .hello(let contributions):
                                self.registerExtensionKitCommands(
                                    contributions.commands, from: identity)
                                if identity.bundleIdentifier == ExtensionKitHost.fileToolsID {
                                    ExtrasContributions.update(identity, contributions)
                                }
                                ExtensionKitStatus.report(
                                    identity.bundleIdentifier,
                                    detail: L("ext.connected", "Connected"))
                            case .failure(let failure):
                                if identity.bundleIdentifier == ExtensionKitHost.fileToolsID {
                                    ExtrasContributions.update(nil)
                                }
                                ExtensionKitStatus.report(
                                    identity.bundleIdentifier,
                                    detail: L("ext.failed", "Extension error") + ": " + failure.code
                                )
                            default: break
                            }
                        } catch is CancellationError {
                            return
                        } catch {
                            guard !Task.isCancelled else { return }
                            if identity.bundleIdentifier == ExtensionKitHost.fileToolsID {
                                ExtrasContributions.update(nil)
                            }
                            ExtensionKitStatus.report(
                                identity.bundleIdentifier,
                                detail: L("ext.failed", "Extension error") + ": "
                                    + String(describing: error))
                            extensionKitLog.error(
                                "Extension contribution handshake failed: \(String(describing: error), privacy: .private)"
                            )
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                ExtensionKitStatus.failDiscovery(String(describing: error))
                extensionKitLog.error(
                    "Extension discovery failed: \(String(describing: error), privacy: .private)")
            }
        }
    }

    @objc private func extensionKitPolicyChanged() {
        startExtensionKitDiscovery()
    }

    private func removeExtensionKitCommands() {
        for id in commands.all.map(\.id) where id.hasPrefix("ext.kit.") {
            commands.unregister(id)
        }
    }

    private func registerExtensionKitCommands(
        _ contributions: [ExtensionManifest.Command], from identity: AppExtensionIdentity
    ) {
        for item in contributions
        where !item.id.isEmpty && !item.title.isEmpty && !item.handler.isEmpty {
            let id = "ext.kit.\(identity.bundleIdentifier).\(item.id)"
            let title = String(
                format: L("ext.cmdTitle", "%@: %@"), identity.localizedName, item.title)
            commands.register(
                .init(id: id, title: title) { [weak self] in
                    guard let self else { return }
                    let urls = self.activePane?.selectedLocalURLs() ?? []
                    self.runExtensionKitCommand(item, from: identity, title: title, urls: urls)
                })
        }
    }

    #if DEBUG
    static func checkFileToolsCommandRegistration(
        _ contributions: [ExtensionManifest.Command], from identity: AppExtensionIdentity,
        folder: URL
    ) throws {
        struct UnexpectedCommands: Error {}
        let browser = BrowserViewController(start: folder, persistsSession: false)
        let expectedIDs = Set(contributions.map { "ext.kit.\(identity.bundleIdentifier).\($0.id)" })
        browser.registerExtensionKitCommands(contributions, from: identity)
        guard !expectedIDs.isEmpty, expectedIDs.isSubset(of: browser.commands.all.map(\.id)) else {
            throw UnexpectedCommands()
        }
        browser.removeExtensionKitCommands()
        guard expectedIDs.isDisjoint(with: browser.commands.all.map(\.id)) else {
            throw UnexpectedCommands()
        }
        print("EXTKIT: PASS File Tools command registry install and removal")
    }
    #endif

    func runExtensionKitCommand(
        _ item: ExtensionManifest.Command, from identity: AppExtensionIdentity, title: String,
        urls: [URL]
    ) {
        Task { @MainActor [weak self] in
            do {
                let isExtras =
                    identity.bundleIdentifier == ExtensionKitHost.fileToolsID
                var arguments: [String: JSONValue] = [:]
                if isExtras && item.handler == "markdown" {
                    arguments["urls"] = .array(urls.map { .string($0.absoluteString) })
                }
                let reply = try await AppExtensions.dispatchCommand(for: identity.bundleIdentifier)
                {
                    requirement in
                    try await ExtensionKitHost.invoke(
                        .init(.command(handler: item.handler, arguments: arguments)),
                        on: identity, selectedFiles: urls, requirement: requirement)
                }
                guard let reply else { return }
                switch reply.result {
                case .command(let result):
                    if isExtras && item.handler == "markdown",
                        let text = result.stringValue
                    {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    } else if isExtras && item.handler == "editor",
                        result.boolValue == true
                    {
                        self?.openExtrasSelectionInEditor(urls)
                    } else {
                        let detail =
                            isExtras && item.handler == "dimensions"
                            ? Self.describeFileToolsDimensions(result, selection: urls)
                            : Self.describe(result)
                        self?.presentInfo(title, detail)
                    }
                case .failure(let failure):
                    self?.presentInfo(
                        L("ext.failed", "Extension error"), failure.message)
                default: break
                }
            } catch {
                self?.presentInfo(L("ext.failed", "Extension error"), "\(error)")
            }
        }
    }

    private func openExtrasSelectionInEditor(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard let editor = ExternalEditors.installed().first else {
            presentInfo(L("ext.failed", "Extension error"), L("menu.noEditors", "No editors found"))
            return
        }
        NSWorkspace.shared.open(
            urls, withApplicationAt: editor.url, configuration: .init()
        ) { [weak self] _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                self?.presentInfo(
                    String(format: L("editor.failedTitle", "Couldn’t open in %@"), editor.name),
                    error.localizedDescription)
            }
        }
    }

    static func describeFileToolsDimensions(_ result: JSONValue, selection: [URL]) -> String {
        let unavailable = L("info.unavailable", "unavailable")
        guard case .array(let values) = result, values.count == selection.count,
            !values.isEmpty
        else { return unavailable }
        if values.count == 1 { return values[0].stringValue ?? unavailable }

        let visibleLimit = 8
        var lines = zip(selection, values).prefix(visibleLimit).map { url, value in
            let name = url.lastPathComponent.components(separatedBy: .newlines).joined(
                separator: " ")
            let shortName = name.count > 64 ? String(name.prefix(63)) + "…" : name
            return "\(shortName): \(value.stringValue ?? unavailable)"
        }
        if values.count > visibleLimit {
            lines.append(
                String(format: L("bvc.mirrorMore", "…and %d more."), values.count - visibleLimit))
        }
        return lines.joined(separator: "\n")
    }

    /// Render an extension result as readable text for the info alert.
    static func describe(_ value: JSONValue) -> String {
        switch value {
        case .null: return L("ext.noResult", "Done.")
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let n): return Int(exactly: n).map(String.init) ?? String(n)
        case .array, .object:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
        }
    }
}
