import Foundation
import Testing

@testable import PathemEngine

struct ExtensionKitHostTests {
    @Test func interfaceAllowsOnlyTheFileHandleCollectionAtTheFileArgument() {
        let interface = ExtensionKitHost.makeInterface()
        let selector = #selector(ExtensionKitService.exchange(_:files:reply:))
        let classes = interface.classes(for: selector, argumentIndex: 1, ofReply: false)
        #expect(classes.count == 2)
    }

    @Test func absentReplyTimesOutAndAReceivedReplySucceeds() async throws {
        await #expect(throws: ExtensionKitHost.HostError.timedOut) {
            let _: Data = try await ExtensionKitHost.boundedReply(deadline: .milliseconds(20)) {
                _ in {}
            }
        }
        let reply = try await ExtensionKitHost.boundedReply { complete in
            complete(.success(Data([42])))
            return {}
        }
        #expect(reply == Data([42]))
    }

    @Test func onlySelectedRegularFilesCanBeOpenedAndColumnCountMustMatch() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("selected")
        let link = root.appendingPathComponent("link")
        try Data([42]).write(to: file)
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        let operation = ExtensionKitProtocol.Operation.column(handler: "size", fileCount: 1)

        let files = try ExtensionKitHost.openSelection([file], for: operation)
        #expect(try files[0].readToEnd() == Data([42]))
        #expect(throws: (any Error).self) { try files[0].write(contentsOf: Data([0])) }
        for rejected in [[root], [link], []] {
            #expect(throws: ExtensionKitHost.HostError.invalidFileSelection) {
                try ExtensionKitHost.openSelection(rejected, for: operation)
            }
        }
        #expect(throws: ExtensionKitHost.HostError.invalidFileSelection) {
            try ExtensionKitHost.openSelection([file], for: .hello)
        }
    }

    @Test func columnBatchSendsOneRequestAndKeepsUnavailableRowsInPlace() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        try Data([1]).write(to: a)
        try Data([2]).write(to: b)

        var calls = 0
        let values = try await ExtensionKitHost.columnBatch([a, root, b], handler: "sha256") {
            request, files in
            calls += 1
            #expect(request.operation == .column(handler: "sha256", fileCount: 2))
            let bytes = try files.map { try $0.readToEnd() }
            #expect(bytes == [Data([1]), Data([2])])
            return .column([.string("first"), .string("last")])
        }
        #expect(calls == 1)
        #expect(values == [.string("first"), .null, .string("last")])
    }

}

@Suite struct PeerCodeSigningTests {
    @Test func fileToolsRequirementCompiles() {
        #expect(PeerCodeSigning.isValid(requirement: ExtensionKitHost.fileToolsRequirement))
        #expect(!PeerCodeSigning.isValid(requirement: "not a requirement ((("))
    }

    @Test func thisTestProcessIsRefused() {
        let pid = getpid()
        #expect(throws: PeerCodeSigning.Failure.self) {
            try PeerCodeSigning.verify(pid: pid, requirement: ExtensionKitHost.fileToolsRequirement)
        }
        do {
            try PeerCodeSigning.verify(pid: pid, requirement: ExtensionKitHost.fileToolsRequirement)
            Issue.record("test process satisfied the File Tools requirement")
        } catch let failure as PeerCodeSigning.Failure {
            guard case .requirementNotMet = failure else {
                Issue.record("expected requirementNotMet, got \(failure)")
                return
            }
        } catch { Issue.record("\(error)") }
    }

    @Test func missingPeerAndBadRequirementAreRefused() {
        #expect(throws: PeerCodeSigning.Failure.noPeer) {
            try PeerCodeSigning.verify(pid: 0, requirement: "anchor apple")
        }
        #expect(throws: PeerCodeSigning.Failure.self) {
            try PeerCodeSigning.verify(pid: getpid(), requirement: "(((")
        }
    }

    @Test func positiveControlAcceptsAppleSignedPeer() throws {
        // launchd (pid 1) is Apple-signed, so the check can say yes as well as no.
        try PeerCodeSigning.verify(pid: 1, requirement: "anchor apple")
    }
}
