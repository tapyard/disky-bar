import Foundation
import os
import Testing
@testable import DiskyKit

/// Seeds `count` published snapshots of `root` (oldest first) in `store`.
func seedSnapshots(_ store: SnapshotStore, root: URL, count: Int, now: Date = Date(timeIntervalSince1970: 1_800_000_000)) throws -> [SnapshotFile] {
    try (0..<count).map { i in
        let partial = try store.partialSnapshotURL(root: root)
        FileManager.default.createFile(atPath: partial.path, contents: Data("duckdb\(i)".utf8))
        return try store.publish(partial: partial, root: root, scannedAt: now.addingTimeInterval(Double(i) * 3600))
    }
}

final class Journal: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [String]())
    func add(_ line: String) { lock.withLock { $0.append(line) } }
    var lines: [String] { lock.withLock { $0 } }
}

@Suite struct SnapshotAccessTests {
    let root = URL(fileURLWithPath: "/r/a", isDirectory: true)

    @Test func aPruneWaitsForARunningQueryAndLaterQueriesWaitForThePrune() async throws {
        try await TestDirectory.with { dir in
            let store = SnapshotStore(base: dir)
            let files = try seedSnapshots(store, root: root, count: 3)
            let access = SnapshotAccess(store: store)
            let gate = Gate(), started = Gate(), journal = Journal()
            let oldest = files[0].url.path

            let query = Task {
                await access.read {
                    journal.add("query start")
                    started.open()
                    await gate.wait()
                    journal.add("query end, file exists: \(FileManager.default.fileExists(atPath: oldest))")
                }
            }
            await started.wait()
            let prune = Task { () -> Int in
                let results = await access.prune([files[0]], root: root)
                journal.add("pruned")
                return results.count { if case .success = $0 { true } else { false } }
            }
            let later = Task { await access.read { journal.add("later query, file exists: \(FileManager.default.fileExists(atPath: oldest))") } }
            try await Task.sleep(for: .milliseconds(100))
            #expect(journal.lines == ["query start"], "the prune and the later query wait")
            #expect(FileManager.default.fileExists(atPath: oldest))
            gate.open()
            await query.value
            #expect(await prune.value == 1)
            await later.value
            #expect(journal.lines == ["query start", "query end, file exists: true", "pruned", "later query, file exists: false"])
        }
    }

    @Test func queriesShareTheGate() async throws {
        let access = SnapshotAccess(store: SnapshotStore(base: URL(fileURLWithPath: "/nonexistent-store")))
        let gate = Gate(), both = OSAllocatedUnfairLock(initialState: 0)
        async let a: Void = access.read { both.withLock { $0 += 1 }; await gate.wait() }
        async let b: Void = access.read { both.withLock { $0 += 1 }; await gate.wait() }
        for _ in 0..<100 where both.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(both.withLock { $0 } == 2, "two queries run at once")
        gate.open()
        _ = await (a, b)
    }

    @Test func aListingQueuedBehindAPruneSeesThePrunedFolder() async throws {
        try await TestDirectory.with { dir in
            let store = SnapshotStore(base: dir)
            let files = try seedSnapshots(store, root: root, count: 4)
            let access = SnapshotAccess(store: store)
            let gate = Gate(), started = Gate()
            let query = Task { await access.read { started.open(); await gate.wait() } }
            await started.wait()
            let prune = Task { await access.prune([files[0]], root: root) }
            let listing = Task { await access.listing(root: root, keep: 3) }
            try await Task.sleep(for: .milliseconds(100))
            #expect(FileManager.default.fileExists(atPath: files[0].url.path), "the prune waits for the query")
            gate.open()
            await query.value
            _ = await prune.value
            let seen = await listing.value
            #expect(seen.snapshots.map(\.url) == [files[3], files[2], files[1]].map(\.url), "listed after the prune, never half-way")
            #expect(seen.old.isEmpty)
        }
    }

    @Test func aListingRunsAlongsideRunningQueries() async throws {
        try await TestDirectory.with { dir in
            let store = SnapshotStore(base: dir)
            _ = try seedSnapshots(store, root: root, count: 4)
            let access = SnapshotAccess(store: store)
            let gate = Gate(), started = Gate()
            let query = Task { await access.read { started.open(); await gate.wait() } }
            await started.wait()
            let seen = await access.listing(root: root, keep: 3)
            let bytes = await access.totalBytes()
            #expect(seen.snapshots.count == 4 && seen.old.count == 1 && bytes > 0)
            gate.open()
            await query.value
        }
    }

    @Test func aThrowingQueryReleasesTheGate() async throws {
        let access = SnapshotAccess(store: SnapshotStore(base: URL(fileURLWithPath: "/nonexistent-store")))
        struct Boom: Error {}
        await #expect(throws: Boom.self) { try await access.read { throw Boom() } }
        let results = await access.prune([], root: root)
        #expect(results.isEmpty)
    }
}

@MainActor
@Suite struct ReviewModelTests {
    let root = URL(fileURLWithPath: "/r/a", isDirectory: true)

    func rig(_ dir: URL, keep: Int = 3, snapshots: Int = 5) throws -> (ReviewModel, SnapshotStore, SnapshotAccess, [SnapshotFile], ChangeCounter) {
        let store = SnapshotStore(base: dir)
        let files = try seedSnapshots(store, root: root, count: snapshots)
        let access = SnapshotAccess(store: store)
        let counter = ChangeCounter()
        let model = ReviewModel(access: access, keep: { keep }, onChanged: { counter.count += 1 })
        return (model, store, access, files, counter)
    }

    @Test func itOffersTheOldSnapshotsNeverTheNewestAndDeletesOnlyOnDelete() async throws {
        try await withScratch { dir in
            let (model, store, _, files, counter) = try rig(dir)
            await model.open(roots: [root])
            #expect(model.isOpen)
            #expect(model.entries.map(\.file.url) == [files[1].url, files[0].url], "the two beyond the newest three, newest of them first")
            #expect(!model.entries.contains { $0.file.url == files[4].url })
            #expect(FileManager.default.fileExists(atPath: files[0].url.path), "opening deletes nothing")
            #expect(model.selectedBytes == files[0].bytes + files[1].bytes)
            model.toggle(model.entries[0])
            await model.delete()
            #expect(!FileManager.default.fileExists(atPath: files[0].url.path) && FileManager.default.fileExists(atPath: files[1].url.path))
            #expect(model.entries.map(\.file.url) == [files[1].url] && model.failures.isEmpty && counter.count == 1)
            #expect((try? store.snapshots(root: root).count) == 4)
            #expect(model.isOpen)
            model.toggle(model.entries[0])
            await model.delete()
            #expect(!model.isOpen && ((try? store.snapshots(root: root)) ?? []).count == 3, "the sheet closes when nothing is left")
        }
    }

    @Test func nothingIsOfferedWithinTheRetention() async throws {
        try await withScratch { dir in
            let (model, _, _, _, _) = try rig(dir, keep: 5)
            await model.open(roots: [root])
            #expect(model.entries.isEmpty)
        }
    }

    @Test func theDeletionWaitsForAQueryThatReadsTheFile() async throws {
        try await withScratch { dir in
            let (model, _, access, files, _) = try rig(dir)
            await model.open(roots: [root])
            let gate = Gate(), started = Gate()
            let query = Task { await access.read { started.open(); await gate.wait() } }
            await started.wait()
            let deleting = Task { await model.delete() }
            try await Task.sleep(for: .milliseconds(100))
            #expect(FileManager.default.fileExists(atPath: files[0].url.path) && model.isWorking, "held back by the query")
            gate.open()
            await query.value
            await deleting.value
            #expect(!FileManager.default.fileExists(atPath: files[0].url.path))
        }
    }
}

@MainActor final class ChangeCounter { var count = 0 }
