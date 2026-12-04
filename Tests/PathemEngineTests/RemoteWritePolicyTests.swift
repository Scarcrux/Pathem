import Foundation
import Testing

@testable import PathemEngine

struct RemoteWritePolicyTests {
    @Test(arguments: ["", ".", "..", "child/file", "child\\file", "nul\0byte"])
    func typedNameCannotSelectAnotherPath(name: String) {
        #expect(throws: RemoteError.self) { try RemoteWritePolicy.requireName(name) }
    }

    @Test func dotsInsideOrdinaryNamesAndFreeDestinationsAreAllowed() throws {
        try RemoteWritePolicy.requireName("report..txt")
        let existing = FileEntry(
            name: "Report.txt", isDirectory: false, size: 4, modificationDate: nil)
        #expect(throws: RemoteError.self) {
            try RemoteWritePolicy.requireVacancy("report.txt", in: [existing], protocol: .sftp)
        }
        #expect(throws: RemoteError.self) {
            try RemoteWritePolicy.requireVacancy("Report.txt", in: [existing], protocol: .s3)
        }
        try RemoteWritePolicy.requireVacancy("report.txt", in: [existing], protocol: .s3)
    }

    @Test func s3ErrorBodyCannotAuthorizeSourceDeletion() throws {
        let failure = Data("<Error><Code>InternalError</Code></Error>".utf8)
        let good = Data(
            #"<CopyObjectResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><ETag>"abcd"</ETag></CopyObjectResult>"#
                .utf8)
        #expect(throws: RemoteError.self) { try S3Provider.requireCompletedCopy(failure) }
        try S3Provider.requireCompletedCopy(good)
    }

    @Test func azureSignsTheDestinationPreconditionItSends() throws {
        let connection = RemoteConnection(name: "Azure", proto: .azure, host: "", user: "acct")
        let key = Data([1, 2, 3]).base64EncodedString()
        let date = Date(timeIntervalSince1970: 0)
        var request = AzureBlobProvider.Request(
            method: "PUT", encodedPath: "/container/destination")
        let ordinary = try AzureBlobProvider.build(connection, key, request, date: date).headerArgs
        request.ifNoneMatch = "*"
        let protected = try AzureBlobProvider.build(connection, key, request, date: date).headerArgs
        #expect(protected.contains("If-None-Match: *"))
        #expect(
            protected.first(where: { $0.hasPrefix("Authorization:") })
                != ordinary.first(where: { $0.hasPrefix("Authorization:") }))
    }
}
