import Foundation
import Testing
@testable import DiskyKit

@MainActor
@Suite struct ScanQueueTests {
    let clock = FixedClock()
    let roots = ["/r/a", "/r/b", "/r/c"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    func snapshots(_ store: SnapshotStore, _ root: URL) -> [SnapshotFile] { (try? store.snapshots(root: root)) ?? [] }
    func leftovers(_ store: SnapshotStore, _ root: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: store.directory(for: root).path)) ?? []
    }

    func queue(_ runner: ScriptedRunner, _ dir: URL, sleeps: SleepLog = SleepLog()) -> (ScanQueue, SnapshotStore) {
        let store = SnapshotStore(base: dir)
        let q = ScanQueue(store: store, clock: clock, retryDelay: .seconds(2), sleep: { sleeps.record($0) })
        let client = DiskyClient(binary: .test, runner: runner, physical: true)
        q.clientProvider = { client }
        return (q, store)
    }

    @Test func scansRunOneAtATimeAndAreAllPublished() async throws {
        try await withScratch { dir in
            let gate = Gate()
            let runner = ScriptedRunner { _, _, _ in await gate.wait(); return 0 }
            let (q, store) = queue(runner, dir)
            var outcomes: [ScanOutcome] = []
            q.onFinished = { _, outcome in outcomes.append(outcome) }
            q.enqueue(diskKey: "d", roots: roots)
            #expect(await eventually { q.running?.root == roots[0] })
            #expect(q.waiting.map(\.root) == [roots[1], roots[2]])
            #expect(q.state(of: roots[1]) == .waiting && q.state(of: roots[0]) != .idle)
            #expect(await eventually { q.progress == ScanProgress(scanned: 10, bytes: 2048) })
            gate.open()
            await q.waitUntilIdle()
            #expect(runner.maxConcurrentScans == 1)
            #expect(runner.scannedRoots == roots.map(\.path))
            #expect(outcomes.count == 3 && outcomes.allSatisfy { if case .published = $0 { true } else { false } })
            for root in roots { #expect(snapshots(store, root).count == 1) }
            #expect(!q.isBusy && q.progress == nil)
        }
    }

    @Test func aRootAlreadyQueuedIsNotQueuedTwice() async throws {
        try await withScratch { dir in
            let gate = Gate()
            let (q, _) = queue(.gated(gate), dir)
            q.enqueue(diskKey: "d", roots: [roots[0]])
            q.enqueue(diskKey: "d", roots: [roots[0], roots[1]])
            #expect(await eventually { q.running != nil })
            #expect(q.waiting.map(\.root) == [roots[1]])
            q.cancelAll()
            await q.waitUntilIdle()
        }
    }

    @Test func cancelStopsTheScanAndDiscardsTheUnfinishedFile() async throws {
        try await withScratch { dir in
            let gate = Gate()
            let (q, store) = queue(.gated(gate), dir)
            var outcomes: [ScanOutcome] = []
            q.onFinished = { _, outcome in outcomes.append(outcome) }
            q.enqueue(diskKey: "d", roots: [roots[0], roots[1]])
            #expect(await eventually { q.running?.root == roots[0] })
            #expect(await eventually { q.progress != nil })
            let partial = leftovers(store, roots[0])
            #expect(partial.count == 1 && partial[0].hasSuffix(".partial.db"))
            q.cancel(root: roots[1])
            #expect(q.waiting.isEmpty, "a waiting root is just dropped")
            q.cancel(root: roots[0])
            await q.waitUntilIdle()
            #expect(outcomes == [.cancelled])
            #expect(snapshots(store, roots[0]).isEmpty)
            #expect(leftovers(store, roots[0]).isEmpty)
            #expect(q.failures.isEmpty)
        }
    }

    @Test func aLockedDatabaseIsRetriedThreeTimesTwoSecondsApart() async throws {
        try await withScratch { dir in
            let sleeps = SleepLog()
            let runner = ScriptedRunner { call, _, _ in call < 3 ? 6 : 0 }
            let (q, store) = queue(runner, dir, sleeps: sleeps)
            q.enqueue(diskKey: "d", roots: [roots[0]])
            await q.waitUntilIdle()
            #expect(runner.scannedRoots.count == 4)
            #expect(sleeps.values == [.seconds(2), .seconds(2), .seconds(2)])
            #expect(snapshots(store, roots[0]).count == 1)
            #expect(leftovers(store, roots[0]).count == 1,
                    "the three locked attempts left nothing behind")
        }
    }

    @Test func aStillLockedDatabaseEndsAsAnError() async throws {
        try await withScratch { dir in
            let runner = ScriptedRunner { _, _, _ in 6 }
            let (q, store) = queue(runner, dir)
            q.enqueue(diskKey: "d", roots: [roots[0]])
            await q.waitUntilIdle()
            #expect(runner.scannedRoots.count == 4)
            #expect(q.failures[roots[0].path]?.kind == .lockHeld)
            #expect(snapshots(store, roots[0]).isEmpty)
            #expect(leftovers(store, roots[0]).isEmpty)
        }
    }

    @Test func aFailedScanIsDiscardedAndTheNextRootStillRuns() async throws {
        try await withScratch { dir in
            let runner = ScriptedRunner { call, _, _ in call == 0 ? 3 : 0 }
            let (q, store) = queue(runner, dir)
            q.enqueue(diskKey: "d", roots: [roots[0], roots[1]])
            await q.waitUntilIdle()
            #expect(q.failures[roots[0].path]?.kind == .io)
            #expect(snapshots(store, roots[0]).isEmpty && snapshots(store, roots[1]).count == 1)
        }
    }

    @Test func aGoodScanClearsTheRootsEarlierFailure() async throws {
        try await withScratch { dir in
            let runner = ScriptedRunner { call, _, _ in call == 0 ? 3 : 0 }
            let (q, _) = queue(runner, dir)
            q.enqueue(diskKey: "d", roots: [roots[0]])
            await q.waitUntilIdle()
            #expect(q.failures[roots[0].path] != nil)
            q.enqueue(diskKey: "d", roots: [roots[0]])
            await q.waitUntilIdle()
            #expect(q.failures.isEmpty)
        }
    }

    @Test func withoutDiskyTheScanFailsAsNotInstalled() async throws {
        try await withScratch { dir in
            let (q, _) = queue(ScriptedRunner(), dir)
            q.clientProvider = { nil }
            q.enqueue(diskKey: "d", roots: [roots[0]])
            await q.waitUntilIdle()
            #expect(q.failures[roots[0].path]?.kind == .notInstalled)
        }
    }

    @Test func publishedSnapshotsAreNamedByTheClock() async throws {
        try await withScratch { dir in
            let (q, store) = queue(ScriptedRunner(), dir)
            q.enqueue(diskKey: "d", roots: [roots[0]])
            await q.waitUntilIdle()
            #expect(snapshots(store, roots[0]).first?.date == clock.now())
        }
    }
}

final class SleepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Duration] = []
    var values: [Duration] { lock.withLock { recorded } }
    func record(_ d: Duration) { lock.withLock { recorded.append(d) } }
}
