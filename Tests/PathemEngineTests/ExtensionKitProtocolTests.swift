import Foundation
import Testing

@testable import PathemEngine

struct ExtensionKitProtocolTests {
    @Test func versionAndReplyIdentityAreChecked() throws {
        let request = ExtensionKitProtocol.Request(.hello)
        let old = ExtensionKitProtocol.Request(.hello, version: 0)
        #expect(throws: ExtensionKitProtocol.ContractError.versionMismatch) {
            try ExtensionKitProtocol.decodeRequest(JSONEncoder().encode(old))
        }
        let contributions = ExtensionKitProtocol.Contributions(
            .init(commands: [.init(id: "sample", title: "Sample", handler: "sample")]))
        let reply = ExtensionKitProtocol.Reply(requestID: request.id, result: .hello(contributions))
        let encoded = try JSONEncoder().encode(reply)
        #expect(try ExtensionKitProtocol.decodeReply(encoded, for: request) == reply)
        #expect(throws: ExtensionKitProtocol.ContractError.mismatchedReply) {
            try ExtensionKitProtocol.decodeReply(encoded, for: .init(.hello))
        }
    }

    @Test func columnBatchesAreBoundedAndRepliesMatchTheRequestedCount() throws {
        let valid = ExtensionKitProtocol.Request(.column(handler: "size", fileCount: 2))
        #expect(try ExtensionKitProtocol.decodeRequest(JSONEncoder().encode(valid)) == valid)
        let oversized = ExtensionKitProtocol.Request(
            .column(handler: "size", fileCount: ExtensionKitProtocol.maximumColumnBatch + 1))
        #expect(throws: ExtensionKitProtocol.ContractError.invalidColumnBatch) {
            try ExtensionKitProtocol.decodeRequest(JSONEncoder().encode(oversized))
        }
        let short = ExtensionKitProtocol.Reply(requestID: valid.id, result: .column([.null]))
        #expect(throws: ExtensionKitProtocol.ContractError.mismatchedReply) {
            try ExtensionKitProtocol.decodeReply(JSONEncoder().encode(short), for: valid)
        }
    }
}
