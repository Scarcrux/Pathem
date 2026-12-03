import CryptoKit
import ExtensionFoundation
import Foundation
import ImageIO
import PathemEngine

@main
struct Extras: AppExtension {
    var configuration: Configuration { Configuration() }
}

struct Configuration: AppExtensionConfiguration {
    func accept(connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = ExtensionKitHost.makeInterface()
        connection.exportedObject = ExtrasService()
        connection.resume()
        return true
    }
}

final class ExtrasService: NSObject, ExtensionKitService {
    func exchange(_ bytes: Data, files: [FileHandle], reply: @escaping @Sendable (Data) -> Void) {
        guard let request = try? ExtensionKitProtocol.decodeRequest(bytes) else {
            reply(Data())
            return
        }
        let result = handle(request.operation, files: files)
        let response = ExtensionKitProtocol.Reply(requestID: request.id, result: result)
        reply((try? JSONEncoder().encode(response)) ?? Data())
    }

    private func handle(
        _ operation: ExtensionKitProtocol.Operation, files: [FileHandle]
    ) -> ExtensionKitProtocol.Result {
        switch operation {
        case .hello where files.isEmpty:
            return .hello(
                .init(
                    .init(
                        commands: [
                            .init(
                                id: "markdown", title: "Copy as Markdown Links", handler: "markdown"
                            ),
                            .init(
                                id: "dimensions", title: "Image Dimensions", handler: "dimensions"),
                            .init(id: "editor", title: "Open in Editor", handler: "editor"),
                        ],
                        columns: [
                            .init(id: "sha256", title: "SHA-256", handler: "sha256"),
                            .init(
                                id: "dimensions", title: "Image Dimensions", handler: "dimensions"),
                        ],
                        menuItems: [
                            .init(command: "editor", menu: "file"),
                            .init(command: "markdown", menu: "file"),
                            .init(command: "dimensions", menu: "file"),
                        ]
                    )))
        case .command(handler: "markdown", arguments: let args):
            return markdown(args, count: files.count)
        case .command(handler: "dimensions", arguments: _) where !files.isEmpty:
            return .command(.array(files.map(dimensions)))
        case .command(handler: "editor", arguments: _) where !files.isEmpty:
            // The host may act only on the original selection after the explicit command.
            return .command(.bool(true))
        case .column(handler: "sha256", fileCount: let count) where files.count == count:
            return .column(files.map(sha256))
        case .column(handler: "dimensions", fileCount: let count) where files.count == count:
            return .column(files.map(dimensions))
        default:
            return failure("invalid_input", "This action needs a supported local file selection.")
        }
    }

    private func markdown(_ arguments: [String: JSONValue], count: Int)
        -> ExtensionKitProtocol.Result
    {
        guard case .array(let items) = arguments["urls"], !items.isEmpty, items.count == count
        else {
            return failure("invalid_input", "Select the files to link.")
        }
        var lines: [String] = []
        for item in items {
            guard let value = item.stringValue, let url = URL(string: value), url.isFileURL else {
                return failure("invalid_input", "Markdown links require local file URLs.")
            }
            let label = url.lastPathComponent
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
                .components(separatedBy: .newlines).joined(separator: " ")
            let destination = url.absoluteString
                .replacingOccurrences(of: "<", with: "%3C")
                .replacingOccurrences(of: ">", with: "%3E")
            lines.append("[\(label)](<\(destination)>)")
        }
        return .command(.string(lines.joined(separator: "\n")))
    }

    private func dimensions(_ file: FileHandle) -> JSONValue {
        // Limit input before ImageIO sees it, and read metadata without allocating a bitmap.
        let limit = 16 * 1024 * 1024
        guard let data = try? file.read(upToCount: limit + 1), data.count <= limit,
            let image = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return .null }
        return .string("\(width) × \(height)")
    }

    private func sha256(_ file: FileHandle) -> JSONValue {
        let limit = 16 * 1024 * 1024
        do {
            let data = try file.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { return .null }
            return .string(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        } catch {
            return .null
        }
    }

    private func failure(_ code: String, _ message: String) -> ExtensionKitProtocol.Result {
        .failure(.init(code: code, message: message, recoverable: false))
    }
}
