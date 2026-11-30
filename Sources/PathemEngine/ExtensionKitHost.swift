import Darwin
import ExtensionFoundation
import Foundation

/// Discovers system-enabled extensions and opens a short-lived connection for each call.
public enum ExtensionKitHost {
    public enum HostError: Error, Equatable {
        case noProxy
        case timedOut
        case unexpectedExtensionPoint
        case invalidFileSelection
    }

    public static func enabledExtensions() throws -> AppExtensionIdentity.Identities {
        try AppExtensionIdentity.matching(
            appExtensionPointIDs: ExtensionKitProtocol.pointIdentifier)
    }

    public static func invoke(
        _ request: ExtensionKitProtocol.Request, on identity: AppExtensionIdentity,
        selectedFiles: [URL] = []
    ) async throws -> ExtensionKitProtocol.Reply {
        try Task.checkCancellation()
        let bytes = try JSONEncoder().encode(request)
        _ = try ExtensionKitProtocol.decodeRequest(bytes)
        guard identity.extensionPointIdentifier == ExtensionKitProtocol.pointIdentifier else {
            throw HostError.unexpectedExtensionPoint
        }
        let files = try openSelection(selectedFiles, for: request.operation)

        // LaunchServices owns approval and process creation. A timeout also covers a
        // launch that never returns, so the caller can abandon the request.
        let reply = try await boundedReply { complete in
            let operation = Task {
                do {
                    let process = try await AppExtensionProcess(
                        configuration: .init(appExtensionIdentity: identity))
                    defer { process.invalidate() }
                    try Task.checkCancellation()
                    let connection = try process.makeXPCConnection()
                    defer { connection.invalidate() }
                    connection.remoteObjectInterface = makeInterface()
                    connection.resume()
                    try Task.checkCancellation()
                    let data = try await boundedReply { finish in
                        let proxy =
                            connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                                finish(.failure(error))
                            } as? ExtensionKitService
                        guard let proxy else {
                            finish(.failure(HostError.noProxy))
                            return {}
                        }
                        proxy.exchange(bytes, files: files) { @Sendable data in
                            finish(.success(data))
                        }
                        return {}
                    }
                    complete(.success(data))
                } catch {
                    complete(.failure(error))
                }
            }
            return { operation.cancel() }
        }
        return try ExtensionKitProtocol.decodeReply(reply, for: request)
    }

    public static func makeInterface() -> NSXPCInterface {
        let interface = NSXPCInterface(with: ExtensionKitService.self)
        let classes = NSSet(array: [NSArray.self, FileHandle.self]) as! Set<AnyHashable>
        interface.setClasses(
            classes, for: #selector(ExtensionKitService.exchange(_:files:reply:)),
            argumentIndex: 1, ofReply: false)
        return interface
    }

    static func openSelection(
        _ urls: [URL], for operation: ExtensionKitProtocol.Operation
    ) throws -> [FileHandle] {
        guard urls.count <= ExtensionKitProtocol.maximumColumnBatch else {
            throw HostError.invalidFileSelection
        }
        switch operation {
        case .hello where !urls.isEmpty:
            throw HostError.invalidFileSelection
        case .column(_, let count) where count != urls.count:
            throw HostError.invalidFileSelection
        default: break
        }
        return try urls.map { url in
            guard url.isFileURL else { throw HostError.invalidFileSelection }
            let fd = url.withUnsafeFileSystemRepresentation { path in
                path.map { open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1
            }
            guard fd >= 0 else { throw HostError.invalidFileSelection }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                close(fd)
                throw HostError.invalidFileSelection
            }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
    }

    /// Cancellation, timeout and callbacks may race. Only the winner resumes the caller.
    static func boundedReply(
        deadline: Duration = .seconds(10),
        start: (@escaping @Sendable (Swift.Result<Data, Error>) -> Void) -> (@Sendable () -> Void)
    ) async throws -> Data {
        let stream = AsyncThrowingStream<Data, Error>.makeStream()
        let timeout = Task {
            do { try await Task.sleep(for: deadline) } catch { return }
            stream.continuation.finish(throwing: HostError.timedOut)
        }
        let cancel = start { result in
            switch result {
            case .success(let data):
                stream.continuation.yield(data)
                stream.continuation.finish()
            case .failure(let error): stream.continuation.finish(throwing: error)
            }
        }
        defer {
            timeout.cancel()
            cancel()
            stream.continuation.finish()
        }
        var iterator = stream.stream.makeAsyncIterator()
        guard let data = try await iterator.next() else { throw CancellationError() }
        return data
    }
}
