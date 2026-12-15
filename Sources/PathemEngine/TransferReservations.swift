import Foundation

/// Reserve whole destination directories because Keep Both can generate new sibling names.
/// All access is serialized by the browser's main actor.
public struct TransferReservations {
    private var active: [UUID: Set<String>] = [:]
    public init() {}
    public var isEmpty: Bool { active.isEmpty }

    private func paths(_ urls: [URL]) -> Set<String> {
        Set(
            urls.flatMap { url in
                [
                    url.standardizedFileURL.path,
                    url.resolvingSymlinksInPath().standardizedFileURL.path,
                ]
                .map { $0.precomposedStringWithCanonicalMapping.lowercased() }
            })
    }

    public func conflicts(with urls: [URL]) -> Bool {
        guard !active.isEmpty else { return false }
        let candidates = paths(urls)
        return active.values.contains { held in
            held.contains { path in
                candidates.contains { other in
                    path == other || path == "/" || other == "/"
                        || path.hasPrefix(other + "/") || other.hasPrefix(path + "/")
                }
            }
        }
    }

    public mutating func reserve(_ urls: [URL]) -> UUID? {
        guard !urls.isEmpty, !conflicts(with: urls) else { return nil }
        let token = UUID()
        active[token] = paths(urls)
        return token
    }

    public mutating func release(_ token: UUID) {
        active[token] = nil
    }
}
