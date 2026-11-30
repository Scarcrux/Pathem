import AppKit
import ExtensionFoundation
import OSLog
import PathemEngine

private let extensionKitLog = Logger(subsystem: "com.scarcrux.pathem", category: "ExtensionKit")

@MainActor
extension BrowserViewController {
    func startExtensionKitDiscovery() {
        extensionKitDiscovery?.cancel()
        // The standalone SwiftPM binary has no registered production extension point.
        guard AppExtensions.enabled, !PathemApp.isAutomationLaunch,
            Bundle.main.bundleIdentifier == "com.scarcrux.pathem"
        else { return }
        extensionKitDiscovery = Task { [weak self] in
            do {
                for await identities in try ExtensionKitHost.enabledExtensions() {
                    guard !Task.isCancelled, self != nil else { return }
                    self?.removeExtensionKitCommands()
                    for identity in identities {
                        do {
                            let reply = try await ExtensionKitHost.invoke(
                                .init(.hello), on: identity)
                            guard !Task.isCancelled, let self else { return }
                            if case .hello(let contributions) = reply.result {
                                self.registerExtensionKitCommands(
                                    contributions.commands, from: identity)
                            }
                        } catch is CancellationError {
                            return
                        } catch {
                            extensionKitLog.error(
                                "Extension contribution handshake failed: \(String(describing: error), privacy: .private)"
                            )
                        }
                    }
                }
            } catch {
                extensionKitLog.error(
                    "Extension discovery failed: \(String(describing: error), privacy: .private)")
            }
        }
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
                    Task { @MainActor [weak self] in
                        do {
                            let reply = try await ExtensionKitHost.invoke(
                                .init(.command(handler: item.handler, arguments: [:])),
                                on: identity, selectedFiles: urls)
                            switch reply.result {
                            case .command(let result):
                                self?.presentInfo(title, Self.describe(result))
                            case .failure(let failure):
                                self?.presentInfo(
                                    L("ext.failed", "Extension error"), failure.message)
                            default: break
                            }
                        } catch {
                            self?.presentInfo(L("ext.failed", "Extension error"), "\(error)")
                        }
                    }
                })
        }
    }
}
