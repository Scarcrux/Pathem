import Foundation

public enum RemoteWritePolicy {
    /// A typed name is one filename component, so it can't change the remote parent.
    public static func requireName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..",
            !name.contains("/"), !name.contains("\\"), !name.utf8.contains(0)
        else {
            throw RemoteError.unsupported("Enter a single file or folder name.")
        }
    }

    /// Protocols without conditional writes get a fresh conflict check before each upload.
    public static func requireVacancy(
        _ name: String, in entries: [FileEntry], protocol proto: RemoteConnection.Proto
    ) throws {
        let caseSensitive = proto == .s3 || proto == .azure
        let exists = entries.contains {
            caseSensitive ? $0.name == name : $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
        if exists {
            throw RemoteError.unsupported(
                "An item named “\(name)” already exists at the destination.")
        }
    }
}
