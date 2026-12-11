import Foundation
import Testing

/// R5b: the Removal code moves to the Trash and never deletes; only `SnapshotPruner` (the app's
/// own snapshot files) may. The query code deletes nothing either.
@Suite struct RemovalSourceGuardTests {
    @Test func onlyTheSnapshotPrunerDeletes() throws {
        let sources = TestDirectory.repositoryRoot.appending(path: "Sources/DiskyKit")
        let files = ["Removal", "Query"].flatMap { folder in
            (FileManager.default.enumerator(at: sources.appending(path: folder), includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "swift" }
        }
        #expect(files.contains { $0.lastPathComponent == "Remover.swift" })
        for file in files where file.lastPathComponent != "SnapshotPruner.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for word in ["removeItem", "unlink", "rmdir", "remove_dir_all", "trashItem", "removefile"] {
                #expect(!text.contains(word), "\(file.lastPathComponent) mentions \(word)")
            }
        }
    }
}
