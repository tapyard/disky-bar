import Foundation
import Testing
@testable import DiskyKit

@Suite struct SnapshotPrunerTests {
    static let root = URL(fileURLWithPath: "/Users/someone/project")

    /// Three final snapshots of `root` (oldest with a `.wal`), newest first.
    func withStore(_ body: (SnapshotStore, [SnapshotFile], URL) throws -> Void) throws {
        try TestDirectory.with { dir in
            let store = SnapshotStore(base: dir.appending(path: "snapshots"))
            let folder = store.directory(for: Self.root)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in ["2026-12-01_10-00-00.db", "2026-12-01_10-00-00.db.wal", "2026-12-02_10-00-00.db", "2026-12-03_10-00-00.db"] {
                try Data("db".utf8).write(to: folder.appending(path: name))
            }
            try body(store, try store.snapshots(root: Self.root), dir)
        }
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func deletesOldSnapshotsWithTheirWalButNeverTheNewest() throws {
        try withStore { store, files, _ in
            #expect(files.count == 3)
            let results = SnapshotPruner(store: store).prune(Array(files.reversed()), root: Self.root)
            #expect(results.compactMap { try? $0.get().url } == [files[2].url, files[1].url])
            #expect(results.last == .failure(.newest))
            #expect(!exists(files[2].url) && !exists(URL(fileURLWithPath: files[2].url.path + ".wal")) && !exists(files[1].url))
            let left = try store.snapshots(root: Self.root)
            #expect(left.map(\.url) == [files[0].url])
        }
    }

    @Test func refusesFilesOutsideTheRootsFolderAndNonFinalNames() throws {
        try withStore { store, files, dir in
            let folder = store.directory(for: Self.root), fm = FileManager.default
            func file(_ url: URL) -> SnapshotFile { SnapshotFile(url: url, date: Date(), bytes: 2) }

            let elsewhere = dir.appending(path: "elsewhere/2026-11-01_10-00-00.db")
            let otherRoot = store.directory(for: URL(fileURLWithPath: "/other")).appending(path: "2026-11-01_10-00-00.db")
            let partial = folder.appending(path: ".1234.partial.db"), notes = folder.appending(path: "notes.db")
            let dirNamedLikeASnapshot = folder.appending(path: "2026-11-02_10-00-00.db")
            for url in [elsewhere, otherRoot, partial, notes] {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url)
            }
            try fm.createDirectory(at: dirNamedLikeASnapshot.appending(path: "inside"), withIntermediateDirectories: true)
            let escaping = URL(fileURLWithPath: folder.path + "/../" + otherRoot.deletingLastPathComponent().lastPathComponent
                               + "/2026-11-01_10-00-00.db")

            let results = SnapshotPruner(store: store).prune(
                [elsewhere, otherRoot, escaping, partial, notes, dirNamedLikeASnapshot].map(file), root: Self.root)
            #expect(results == [.failure(.outsideStore), .failure(.outsideStore), .failure(.outsideStore),
                                .failure(.notAFinalSnapshot), .failure(.notAFinalSnapshot), .failure(.notAFinalSnapshot)])
            for url in [elsewhere, otherRoot, partial, notes, dirNamedLikeASnapshot.appending(path: "inside")] {
                #expect(exists(url), "\(url.lastPathComponent)")
            }
            let left = try store.snapshots(root: Self.root).map(\.url)
            #expect(Set(files.map(\.url)).isSubset(of: left))
        }
    }

    /// `<dir>/outside` with three final-named files: what a symlink in the store would point at.
    func makeOutside(_ dir: URL) throws -> [URL] {
        let outside = dir.appending(path: "outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        return try ["2026-12-01_10-00-00.db", "2026-12-01_10-00-00.db.wal", "2026-12-02_10-00-00.db", "2026-12-03_10-00-00.db"].map { name in
            let url = outside.appending(path: name)
            try Data("theirs".utf8).write(to: url)
            return url
        }
    }

    @Test func nothingIsDeletedThroughASymlinkedRootFolder() throws {
        try TestDirectory.with { dir in
            let outside = try makeOutside(dir)
            let store = SnapshotStore(base: dir.appending(path: "snapshots"))
            let folder = store.directory(for: Self.root)
            try FileManager.default.createDirectory(at: store.base, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside[0].deletingLastPathComponent())
            let files = ["2026-12-01_10-00-00.db", "2026-12-02_10-00-00.db"].map {
                SnapshotFile(url: folder.appending(path: $0), date: Date(), bytes: 6)
            }
            #expect(SnapshotPruner(store: store).prune(files, root: Self.root) == [.failure(.outsideStore), .failure(.outsideStore)])
            #expect(outside.allSatisfy(exists))
        }
    }

    @Test func nothingIsDeletedThroughASymlinkedStoreBase() throws {
        try TestDirectory.with { dir in
            let outside = try makeOutside(dir)
            let real = SnapshotStore(base: dir.appending(path: "real-base"))
            try FileManager.default.createDirectory(at: real.base, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: real.directory(for: Self.root), withDestinationURL: outside[0].deletingLastPathComponent())
            let linkedBase = dir.appending(path: "snapshots")
            try FileManager.default.createSymbolicLink(at: linkedBase, withDestinationURL: real.base)
            let store = SnapshotStore(base: linkedBase)
            let file = SnapshotFile(url: store.directory(for: Self.root).appending(path: "2026-12-01_10-00-00.db"), date: Date(), bytes: 6)
            #expect(SnapshotPruner(store: store).prune([file], root: Self.root) == [.failure(.outsideStore)])
            #expect(outside.allSatisfy(exists))
        }
    }

    @Test func aSymlinkedSnapshotFileIsRefusedAndItsTargetKept() throws {
        try withStore { store, _, dir in
            let outside = try makeOutside(dir)
            let link = store.directory(for: Self.root).appending(path: "2026-11-01_10-00-00.db")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside[0])
            let result = SnapshotPruner(store: store).prune([SnapshotFile(url: link, date: Date(), bytes: 6)], root: Self.root)
            #expect(result == [.failure(.notAFinalSnapshot)])
            #expect(exists(outside[0]))
        }
    }

    @Test func theWalGoesFirstAndAFailureKeepsTheSnapshot() throws {
        try withStore { store, files, _ in
            let oldest = files[2].url, wal = URL(fileURLWithPath: oldest.path + ".wal")
            let folder = store.directory(for: Self.root)
            let pruner = SnapshotPruner(store: store)

            // The folder is read-only: the `.wal` cannot be removed, so the `.db` is not touched.
            #expect(chmod(folder.path, 0o555) == 0)
            let readOnly = pruner.prune([files[2]], root: Self.root)
            #expect(chmod(folder.path, 0o755) == 0)
            guard case .failure(.failed) = try #require(readOnly.first) else { Issue.record("\(readOnly)"); return }
            #expect(exists(oldest) && exists(wal))

            // A `.wal` that is not a file: refused, the `.db` stays.
            try FileManager.default.removeItem(at: wal)
            try FileManager.default.createDirectory(at: wal, withIntermediateDirectories: true)
            guard case .failure(.failed) = try #require(pruner.prune([files[2]], root: Self.root).first) else {
                Issue.record("a directory .wal was not refused"); return
            }
            #expect(exists(oldest))

            // No `.wal` at all is fine.
            try FileManager.default.removeItem(at: wal)
            #expect(pruner.prune([files[2], files[1]], root: Self.root) == [.success(files[2]), .success(files[1])])
            #expect(!exists(oldest) && !exists(files[1].url) && exists(files[0].url))
        }
    }

    @Test func theOnlySnapshotIsTheNewest() throws {
        try withStore { store, files, _ in
            let pruner = SnapshotPruner(store: store)
            _ = pruner.prune([files[1], files[2]], root: Self.root)
            #expect(pruner.prune([files[0]], root: Self.root) == [.failure(.newest)])
            #expect(exists(files[0].url))
        }
    }
}
