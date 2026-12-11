import Foundation
import Testing

/// AGENTS.md: nothing destructive without the person. The app never asks disky to remove files.
@Suite struct SourceGuardTests {
    @Test func noSourceFileMentionsApplyOrReversible() throws {
        let sources = TestDirectory.repositoryRoot.appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("--apply"), "\(file.lastPathComponent) mentions --apply")
            #expect(!text.contains("--reversible"), "\(file.lastPathComponent) mentions --reversible")
        }
    }
}
