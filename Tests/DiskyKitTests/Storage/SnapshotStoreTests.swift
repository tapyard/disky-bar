import Foundation
import Testing
@testable import DiskyKit

@Suite struct SnapshotStoreTests {
    let root = URL(fileURLWithPath: "/Users/me/dev/project")
    /// 2026-12-11 20:04:02 UTC
    let t0 = Date(timeIntervalSince1970: 1_797_019_442)

    func store(in dir: URL) -> SnapshotStore { SnapshotStore(base: dir.appending(path: "snapshots")) }

    /// A scan that finished: the partial exists with some bytes.
    func finishedPartial(_ store: SnapshotStore, bytes: Int = 10) throws -> URL {
        let partial = try store.partialSnapshotURL(root: root)
        try Data(repeating: 1, count: bytes).write(to: partial)
        return partial
    }

    @Test func rootKeyIsNameAndEightHexOfThePathHash() {
        let store = SnapshotStore(base: URL(fileURLWithPath: "/s"))
        let key = store.rootKey(for: root)
        #expect(key.wholeMatch(of: /project-[0-9a-f]{8}/) != nil)
        #expect(store.rootKey(for: URL(fileURLWithPath: "/Users/me/dev/project/")) == key, "trailing slash and standardizing do not matter")
        #expect(store.rootKey(for: URL(fileURLWithPath: "/Users/me/dev/../dev/project")) == key)
        #expect(store.rootKey(for: URL(fileURLWithPath: "/Users/me/other/project")) != key, "same name, other path")
    }

    @Test func rootKeyIsAlwaysASafeFolderName() {
        let store = SnapshotStore(base: URL(fileURLWithPath: "/s"))
        #expect(store.rootKey(for: URL(fileURLWithPath: "/")).hasPrefix("root-"))
        for name in [".t3", "my docs & «ключ»", "a:b", String(repeating: "x", count: 200), "..", "-rf"] {
            let key = store.rootKey(for: URL(fileURLWithPath: "/v/\(name)"))
            #expect(key.wholeMatch(of: /[A-Za-z0-9_\-.]{1,60}/) != nil, "\(key)")
            #expect(!key.hasPrefix("."), "\(key)")
        }
    }

    @Test func partialIsAFreshHiddenPathInACreatedFolderAndNeverAFile() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let a = try store.partialSnapshotURL(root: root), b = try store.partialSnapshotURL(root: root)
            #expect(a != b)
            #expect(a.deletingLastPathComponent() == store.directory(for: root))
            #expect(a.lastPathComponent.wholeMatch(of: /\.[0-9A-F-]{36}\.partial\.db/) != nil)
            #expect(FileManager.default.fileExists(atPath: store.directory(for: root).path))
            #expect(!FileManager.default.fileExists(atPath: a.path), "DuckDB creates the file itself")
        }
    }

    @Test func publishNamesTheFileAfterTheDateInUTC() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let partial = try finishedPartial(store, bytes: 123)
            let file = try store.publish(partial: partial, root: root, scannedAt: t0.addingTimeInterval(0.9))
            #expect(file.url.lastPathComponent == "2026-12-11_20-04-02.db")
            #expect(file.date == t0 && file.bytes == 123)
            #expect(!FileManager.default.fileExists(atPath: partial.path))
        }
    }

    @Test func twoPublishesInTheSameSecondGiveTwoFilesAndNothingIsOverwritten() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            var files: [SnapshotFile] = []
            for size in [11, 22, 33] {
                files.append(try store.publish(partial: finishedPartial(store, bytes: size), root: root, scannedAt: t0))
            }
            #expect(files.map(\.url.lastPathComponent) == ["2026-12-11_20-04-02.db", "2026-12-11_20-04-02-2.db", "2026-12-11_20-04-02-3.db"])
            #expect(files.map(\.bytes) == [11, 22, 33])
            #expect(try store.snapshots(root: root).map(\.url.lastPathComponent)
                    == ["2026-12-11_20-04-02-3.db", "2026-12-11_20-04-02-2.db", "2026-12-11_20-04-02.db"], "newest first")
            #expect(try Data(contentsOf: files[0].url).count == 11, "the first file is untouched")
        }
    }

    @Test func publishRefusesAWalSidecar() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let partial = try finishedPartial(store)
            try Data([1]).write(to: URL(fileURLWithPath: partial.path + ".wal"))
            #expect(throws: SnapshotStoreError.walRemains(partial)) { try store.publish(partial: partial, root: root, scannedAt: t0) }
            #expect(try store.snapshots(root: root).isEmpty)
        }
    }

    @Test func publishRefusesAnythingButAPartialOfThisRoot() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let elsewhere = dir.appending(path: ".x.partial.db")
            try Data([1]).write(to: elsewhere)
            #expect(throws: SnapshotStoreError.notAPartial(elsewhere)) { try store.publish(partial: elsewhere, root: root, scannedAt: t0) }
            let other = try store.partialSnapshotURL(root: URL(fileURLWithPath: "/Users/me/other"))
            try Data([1]).write(to: other)
            #expect(throws: SnapshotStoreError.notAPartial(other)) { try store.publish(partial: other, root: root, scannedAt: t0) }
            let final = store.directory(for: root).appending(path: "2026-12-11_20-04-02.db")
            try FileManager.default.createDirectory(at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: final)
            #expect(throws: SnapshotStoreError.notAPartial(final)) { try store.publish(partial: final, root: root, scannedAt: t0) }
        }
    }

    @Test func listingIgnoresPartialsSidecarsAndForeignNames() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            _ = try store.publish(partial: finishedPartial(store), root: root, scannedAt: t0)
            _ = try finishedPartial(store)  // an unfinished scan's partial
            let folder = store.directory(for: root)
            for name in ["notes.txt", "2026-12-11_20-04-02.db.wal", "2026-13-01_00-00-00.db", "2026-12-11_20-04-02-1.db",
                         "2026-02-30_00-00-00.db", "2026-12-11_20-04-02-0.db", "x2026-12-11_20-04-02.db", "2026-12-11_20-04-02.DB"] {
                try Data([1]).write(to: folder.appending(path: name))
            }
            #expect(try store.snapshots(root: root).map(\.url.lastPathComponent) == ["2026-12-11_20-04-02.db"])
            #expect(try store.snapshots(root: URL(fileURLWithPath: "/never/scanned")).isEmpty)
        }
    }

    @Test func orderIsDateThenSuffixAndRetentionKeepsTheNewest() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let times = [t0, t0.addingTimeInterval(86_400), t0.addingTimeInterval(-3600), t0.addingTimeInterval(86_400)]
            for t in times { _ = try store.publish(partial: finishedPartial(store), root: root, scannedAt: t) }
            let all = try store.snapshots(root: root).map(\.url.lastPathComponent)
            #expect(all == ["2026-12-12_20-04-02-2.db", "2026-12-12_20-04-02.db", "2026-12-11_20-04-02.db", "2026-12-11_19-04-02.db"])
            #expect(try store.retentionCandidates(root: root, keep: 3).map(\.url.lastPathComponent) == ["2026-12-11_19-04-02.db"])
            #expect(try store.retentionCandidates(root: root, keep: 2).map(\.url.lastPathComponent)
                    == ["2026-12-11_20-04-02.db", "2026-12-11_19-04-02.db"])
            #expect(try store.retentionCandidates(root: root, keep: 4).isEmpty)
            #expect(try store.retentionCandidates(root: root, keep: 10).isEmpty)
            #expect(try store.retentionCandidates(root: root, keep: 0).count == 3, "never the newest, whatever `keep` says")
            #expect(try store.retentionCandidates(root: root, keep: -5).count == 3)
        }
    }

    @Test func removePartialsClearsLeftoversOfEveryRootAndKeepsSnapshots() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let kept = try store.publish(partial: finishedPartial(store), root: root, scannedAt: t0)
            let other = URL(fileURLWithPath: "/Users/me/other")
            let leftovers = [try finishedPartial(store), try store.partialSnapshotURL(root: other)]
            try Data([1]).write(to: leftovers[1])
            try Data([1]).write(to: URL(fileURLWithPath: leftovers[0].path + ".wal"))
            let folder = store.directory(for: root)
            try Data([1]).write(to: folder.appending(path: "keep.txt"))
            try store.removePartials()
            for leftover in leftovers { #expect(!FileManager.default.fileExists(atPath: leftover.path)) }
            #expect(!FileManager.default.fileExists(atPath: leftovers[0].path + ".wal"))
            #expect(FileManager.default.fileExists(atPath: kept.url.path))
            #expect(FileManager.default.fileExists(atPath: folder.appending(path: "keep.txt").path))
        }
    }

    @Test func removePartialsWithNoStoreYetIsFine() throws {
        try TestDirectory.with { dir in try store(in: dir).removePartials() }
    }

    @Test func discardPartialRemovesThePartialAndItsSidecarsOnly() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let kept = try store.publish(partial: finishedPartial(store), root: root, scannedAt: t0)
            let partial = try finishedPartial(store)
            let sibling = try finishedPartial(store)
            try Data([1]).write(to: URL(fileURLWithPath: partial.path + ".wal"))
            try store.discardPartial(partial)
            #expect(!FileManager.default.fileExists(atPath: partial.path))
            #expect(!FileManager.default.fileExists(atPath: partial.path + ".wal"))
            #expect(FileManager.default.fileExists(atPath: sibling.path) && FileManager.default.fileExists(atPath: kept.url.path))
            #expect(throws: SnapshotStoreError.notAPartial(kept.url)) { try store.discardPartial(kept.url) }
            try store.discardPartial(partial)  // already gone: fine
        }
    }

    @Test func totalBytesCountsFinalSnapshotsOfAllRoots() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            #expect(try store.totalBytes() == 0)
            _ = try store.publish(partial: finishedPartial(store, bytes: 100), root: root, scannedAt: t0)
            let other = URL(fileURLWithPath: "/Users/me/other")
            let partial = try store.partialSnapshotURL(root: other)
            try Data(repeating: 1, count: 40).write(to: partial)
            _ = try store.publish(partial: partial, root: other, scannedAt: t0)
            _ = try finishedPartial(store, bytes: 1000)
            #expect(try store.totalBytes() == 140)
        }
    }

    @Test func nameGrammarRoundTrips() {
        #expect(SnapshotStore.fileName(date: t0) == "2026-12-11_20-04-02.db")
        #expect(SnapshotStore.fileName(date: t0, suffix: 7) == "2026-12-11_20-04-02-7.db")
        let parsed = SnapshotStore.parse(fileName: "2026-12-11_20-04-02-7.db")
        #expect(parsed?.date == t0 && parsed?.suffix == 7)
        #expect(SnapshotStore.parse(fileName: "2026-12-11_20-04-02.db")?.suffix == 1)
        #expect(SnapshotStore.parse(fileName: ".2026-12-11_20-04-02.db") == nil)
    }

    // MARK: symlinks and names

    func link(_ at: URL, to destination: URL) throws {
        try FileManager.default.createSymbolicLink(at: at, withDestinationURL: destination)
    }

    @Test func aSymlinkedRootFolderIsRefusedEverywhere() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let outside = dir.appending(path: "outside")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: store.base, withIntermediateDirectories: true)
            try link(store.directory(for: root), to: outside)
            let victim = outside.appending(path: ".\(UUID().uuidString).partial.db")
            try Data([1]).write(to: victim)
            let folder = store.directory(for: root)

            #expect(throws: SnapshotStoreError.notARealDirectory(folder)) { try store.partialSnapshotURL(root: root) }
            #expect(throws: SnapshotStoreError.notARealDirectory(folder)) { try store.snapshots(root: root) }
            #expect(throws: SnapshotStoreError.notARealDirectory(folder)) { try store.retentionCandidates(root: root, keep: 3) }
            #expect(throws: SnapshotStoreError.notARealDirectory(folder)) { try store.publish(partial: folder.appending(path: victim.lastPathComponent), root: root, scannedAt: t0) }
            #expect(throws: SnapshotStoreError.notARealDirectory(folder)) { try store.discardPartial(folder.appending(path: victim.lastPathComponent)) }
            let listed = URL(fileURLWithPath: folder.path)  // as the directory listing names it
            #expect(throws: SnapshotStoreError.notARealDirectory(listed)) { try store.removePartials() }
            #expect(throws: SnapshotStoreError.notARealDirectory(listed)) { try store.totalBytes() }
            #expect(FileManager.default.fileExists(atPath: victim.path), "nothing outside the store was touched")
            #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == [victim.lastPathComponent])
        }
    }

    @Test func aSymlinkedStoreBaseIsRefused() throws {
        try TestDirectory.with { dir in
            let real = dir.appending(path: "real")
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            let store = SnapshotStore(base: dir.appending(path: "base-link"))
            try link(store.base, to: real)
            #expect(throws: SnapshotStoreError.notARealDirectory(store.base)) { try store.partialSnapshotURL(root: root) }
            #expect(throws: SnapshotStoreError.notARealDirectory(store.base)) { try store.totalBytes() }
            #expect(try FileManager.default.contentsOfDirectory(atPath: real.path).isEmpty)
        }
    }

    @Test func aSymlinkedPartialIsNeitherPublishedNorFollowed() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let target = dir.appending(path: "precious.db")
            try Data([7, 7, 7]).write(to: target)
            let partial = try store.partialSnapshotURL(root: root)
            try link(partial, to: target)
            #expect(throws: SnapshotStoreError.notAPartial(partial)) { try store.publish(partial: partial, root: root, scannedAt: t0) }
            #expect(throws: SnapshotStoreError.notAPartial(partial)) { try store.discardPartial(partial) }
            #expect(try store.snapshots(root: root).isEmpty)
            #expect(try Data(contentsOf: target) == Data([7, 7, 7]))
        }
    }

    @Test func aSymlinkNamedLikeASnapshotIsNotListed() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let target = dir.appending(path: "other.db")
            try Data(repeating: 1, count: 500).write(to: target)
            _ = try store.partialSnapshotURL(root: root)
            try link(store.directory(for: root).appending(path: "2026-12-11_20-04-02.db"), to: target)
            #expect(try store.snapshots(root: root).isEmpty)
            #expect(try store.totalBytes() == 0)
        }
    }

    @Test func aPartialNameIsExactlyDotUUIDDotPartialDb() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            _ = try store.partialSnapshotURL(root: root)
            let folder = store.directory(for: root)
            let fake = folder.appending(path: ".mine.partial.db")
            try Data([1]).write(to: fake)
            #expect(throws: SnapshotStoreError.notAPartial(fake)) { try store.publish(partial: fake, root: root, scannedAt: t0) }
            #expect(throws: SnapshotStoreError.notAPartial(fake)) { try store.discardPartial(fake) }
            try store.removePartials()
            #expect(FileManager.default.fileExists(atPath: fake.path), "not a scan partial: left alone")
            let real = try finishedPartial(store)
            try store.removePartials()
            #expect(!FileManager.default.fileExists(atPath: real.path))
        }
    }

    @Test func partialNamesAreCheckedByBytesNotCharacters() {
        let uuid = UUID().uuidString
        #expect(SnapshotStore.isPartialName(".\(uuid).partial.db"))
        #expect(SnapshotStore.isPartialName(".\(uuid.lowercased()).partial.db"))
        for name in [".\(uuid)\u{301}.partial.db", ".\(uuid).partial.db\u{301}", ".\(uuid).partial.dbx", "\(uuid).partial.db",
                     ".\(uuid.dropLast()).partial.db", ".\(String(repeating: "g", count: 36)).partial.db", ".\(uuid).partial.db.wal"] {
            #expect(!SnapshotStore.isPartialName(name), "\(name)")
        }
        #expect(SnapshotStore.isPartialFamily(".\(uuid).partial.db.wal"))
        #expect(SnapshotStore.isPartialFamily(".\(uuid).partial.db"))
        for name in [".\(uuid).partial.db\u{301}", ".\(uuid).partial.dbx", ".\(uuid)\u{301}.partial.db.wal", ".\(uuid).partial.db\u{301}.wal"] {
            #expect(!SnapshotStore.isPartialFamily(name), "\(name)")
        }
    }

    @Test func removePartialsLeavesDirectoriesAndSymlinksWithPartialNames() throws {
        try TestDirectory.with { dir in
            let store = store(in: dir)
            let folder = store.directory(for: root).deletingLastPathComponent().appending(path: store.rootKey(for: root))
            _ = try store.partialSnapshotURL(root: root)
            let uuid = { UUID().uuidString }
            let directory = folder.appending(path: ".\(uuid()).partial.db")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let inner = directory.appending(path: "keep.txt")
            try Data([1]).write(to: inner)
            let sidecarDir = folder.appending(path: "\(directory.lastPathComponent).wal")
            try FileManager.default.createDirectory(at: sidecarDir, withIntermediateDirectories: true)
            let target = dir.appending(path: "target.bin")
            try Data([9]).write(to: target)
            let symlink = folder.appending(path: ".\(uuid()).partial.db")
            try link(symlink, to: target)
            let regular = try finishedPartial(store)

            try store.removePartials()
            #expect(FileManager.default.fileExists(atPath: inner.path), "a directory is not a partial: not removed, not followed")
            #expect(FileManager.default.fileExists(atPath: sidecarDir.path))
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: symlink.path) == target.path)
            #expect(FileManager.default.fileExists(atPath: target.path))
            #expect(!FileManager.default.fileExists(atPath: regular.path), "a regular partial still goes")
        }
    }
}
