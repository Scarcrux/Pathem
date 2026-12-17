import Foundation

/// Each group can be selected together in one containing folder.
public enum RevealPlan {
    /// Keep the first URL for each path, in first-seen parent and selection order.
    public static func groups(_ urls: [URL]) -> [[URL]] {
        var seen = Set<String>()
        var indices = [String: Int]()
        var groups = [[URL]]()
        for url in urls {
            guard url.isFileURL else { continue }
            let host = url.host ?? ""
            guard host.isEmpty || host.lowercased() == "localhost" else { continue }
            let target = url.standardized
            let path = target.path
            guard path.hasPrefix("/"), path != "/", seen.insert(path).inserted else { continue }

            let parent = target.deletingLastPathComponent().path
            if let index = indices[parent] {
                groups[index].append(url)
            } else {
                indices[parent] = groups.count
                groups.append([url])
            }
        }
        return groups
    }
}
