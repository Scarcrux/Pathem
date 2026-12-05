import Foundation
import Testing

@testable import PathemEngine

struct ExtensionKitProtocolTests {
    @Test func decodesStableVersionOneCommandEnvelopes() throws {
        let requestID = try #require(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        let requestBytes = Data(
            #"{"version":1,"id":"11111111-2222-3333-4444-555555555555","operation":{"command":{"handler":"sample","arguments":{"verbose":true}}}}"#
                .utf8)
        let replyBytes = Data(
            #"{"version":1,"requestID":"11111111-2222-3333-4444-555555555555","result":{"command":{"_0":"sample output"}}}"#
                .utf8)
        let request = try ExtensionKitProtocol.decodeRequest(requestBytes)
        #expect(
            request
                == .init(
                    .command(handler: "sample", arguments: ["verbose": .bool(true)]),
                    id: requestID))
        #expect(
            try ExtensionKitProtocol.decodeReply(replyBytes, for: request)
                == .init(requestID: requestID, result: .command(.string("sample output"))))

        let futureBytes = Data(
            #"{"version":2,"id":"11111111-2222-3333-4444-555555555555","operation":{"command":{"handler":"sample","arguments":{"verbose":true}}}}"#
                .utf8)
        #expect(throws: ExtensionKitProtocol.ContractError.versionMismatch) {
            try ExtensionKitProtocol.decodeRequest(futureBytes)
        }
    }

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
