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
        case disabledByContainment(String)
    }

    public static func enabledExtensions() throws -> AppExtensionIdentity.Identities {
        try AppExtensionIdentity.matching(
            appExtensionPointIDs: ExtensionKitProtocol.pointIdentifier)
    }

    public static func invoke(
        _ request: ExtensionKitProtocol.Request, on identity: AppExtensionIdentity,
        selectedFiles: [URL] = [], requirement: String? = nil
    ) async throws -> ExtensionKitProtocol.Reply {
        try Task.checkCancellation()
        guard identity.extensionPointIdentifier == ExtensionKitProtocol.pointIdentifier else {
            throw HostError.unexpectedExtensionPoint
        }
        let files = try openSelection(selectedFiles, for: request.operation)
        return try await exchange(
            request, on: identity, files: files, requirement: requirement)
    }

    public static let fileToolsID = "com.scarcrux.pathem.extras.file-tools"
    public static let fileToolsRequirement =
        "anchor apple generic and identifier \"com.scarcrux.pathem.extras.file-tools\" "
        + "and certificate leaf[subject.OU] = \"K466Z7J2AS\""

    /// Open candidates independently so an unreadable row does not poison a whole batch.
    public static func fileToolsColumn(
        _ handler: String, on identity: AppExtensionIdentity, urls: [URL]
    ) async throws -> [JSONValue] {
        guard identity.bundleIdentifier == fileToolsID,
            identity.extensionPointIdentifier == ExtensionKitProtocol.pointIdentifier,
            urls.count <= ExtensionKitProtocol.maximumColumnBatch
        else { throw HostError.invalidFileSelection }
        return try await columnBatch(urls, handler: handler) { request, files in
            try await exchange(
                request, on: identity, files: files, requirement: fileToolsRequirement
            ).result
        }
    }

    static func columnBatch(
        _ urls: [URL], handler: String,
        send: (ExtensionKitProtocol.Request, [FileHandle]) async throws ->
            ExtensionKitProtocol.Result
    ) async throws -> [JSONValue] {
        try Task.checkCancellation()
        let available = urls.enumerated().compactMap { index, url -> (Int, FileHandle)? in
            guard
                let handle = try? openSelection([url], for: .column(handler: handler, fileCount: 1))
                    .first
            else { return nil }
            return (index, handle)
        }
        var values = [JSONValue](repeating: .null, count: urls.count)
        guard !available.isEmpty else { return values }
        let reply = try await send(
            .init(.column(handler: handler, fileCount: available.count)), available.map { $0.1 })
        if case .column(let computed) = reply {
            for (entry, value) in zip(available, computed) { values[entry.0] = value }
        }
        return values
    }

    private static func exchange(
        _ request: ExtensionKitProtocol.Request, on identity: AppExtensionIdentity,
        files: [FileHandle], requirement: String?
    ) async throws -> ExtensionKitProtocol.Reply {
        try await ExtensionPolicy.shared.guarded(identity.bundleIdentifier) {
            try await exchangeUnguarded(
                request, on: identity, files: files, requirement: requirement)
        }
    }

    private static func exchangeUnguarded(
        _ request: ExtensionKitProtocol.Request, on identity: AppExtensionIdentity,
        files: [FileHandle], requirement: String?
    ) async throws -> ExtensionKitProtocol.Reply {
        let bytes = try JSONEncoder().encode(request)
        _ = try ExtensionKitProtocol.decodeRequest(bytes)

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
                    func send(_ payload: Data, _ handles: [FileHandle]) async throws -> Data {
                        try await boundedReply { finish in
                            let proxy =
                                connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                                    finish(.failure(error))
                                } as? ExtensionKitService
                            guard let proxy else {
                                finish(.failure(HostError.noProxy))
                                return {}
                            }
                            proxy.exchange(payload, files: handles) { @Sendable data in
                                finish(.success(data))
                            }
                            return {}
                        }
                    }
                    // setCodeSigningRequirement crashes on ExtensionKit connections, and
                    // processIdentifier is -1 until the first reply arrives. So a pinned
                    // extension first answers a file-less hello, the peer's signature is
                    // checked, and only then does the real request (and any file) go out.
                    var isHello = false
                    if case .hello = request.operation { isHello = true }
                    var data: Data
                    if let requirement {
                        let hello =
                            isHello
                            ? bytes
                            : try JSONEncoder().encode(
                                ExtensionKitProtocol.Request(.hello))
                        let first = try await send(hello, isHello ? files : [])
                        try PeerCodeSigning.verify(
                            pid: connection.processIdentifier, requirement: requirement)
                        data = isHello ? first : try await send(bytes, files)
                    } else {
                        data = try await send(bytes, files)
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
