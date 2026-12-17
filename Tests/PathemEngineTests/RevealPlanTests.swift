import Foundation
import Testing

@testable import PathemEngine

@Suite struct RevealPlanTests {
    @Test func preservesParentOrderAndSelectsFoldersAlongsideFiles() {
        let folder = URL(fileURLWithPath: "/z/photos", isDirectory: true)
        let other = URL(fileURLWithPath: "/a/photo.jpg", isDirectory: false)
        let file = URL(fileURLWithPath: "/z/notes.txt", isDirectory: false)
        let child = URL(fileURLWithPath: "/z/photos/photo.jpg", isDirectory: false)
        #expect(
            RevealPlan.groups([folder, other, file, child, other]) == [
                [folder, file], [other], [child],
            ])
    }

    @Test func deduplicatesByPathKeepingFirstURL() {
        let folder = URL(string: "file:///z/photos/")!
        let alias = URL(string: "file:///z/./photos")!
        #expect(RevealPlan.groups([folder, alias]) == [[folder]])
    }

    @Test func skipsRootsAndRemoteTargets() {
        let local = URL(string: "file://localhost/notes.txt")!
        let invalid = [
            "file:///", "file:///z/..", "https://example.org/a", "file://server/share/a",
        ]
        .map { URL(string: $0)! }
        #expect(RevealPlan.groups([]).isEmpty)
        #expect(RevealPlan.groups(invalid).isEmpty)
        #expect(RevealPlan.groups(invalid + [local]) == [[local]])
    }
}
