import Foundation
import Testing

@testable import PathemEngine

/// Gives each test its own private "Trash" folder, installed through
/// `TrashProvider.current` (a task local, so parallel tests never share one).
/// Nothing a test trashes can reach the real `~/.Trash`, and the engine's Trash
/// code runs the same inside an outer sandbox as outside it.
struct TempTrash: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    /// The temp Trash of the running test (nil outside a `.tempTrash` test).
    @TaskLocal static var folder: URL?

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("pathem-trash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await TempTrash.$folder.withValue(folder) {
            try await TrashProvider.$current.withValue(.directory(folder)) {
                try await function()
            }
        }
    }
}

extension Trait where Self == TempTrash {
    static var tempTrash: TempTrash { TempTrash() }
}
