import Foundation

/// The one gate for the app's snapshot files (R4): every disky read of a snapshot and every
/// deletion of a snapshot file goes through it, so a prune never runs while a query reads the file.
/// Reads share the gate; a prune has it alone. Requests are served in order, so a waiting prune is
/// not starved by later reads.
public actor SnapshotAccess {
    private let store: SnapshotStore
    private let pruner: SnapshotPruner
    private var readers = 0
    private var writing = false
    private var queue: [(write: Bool, resume: CheckedContinuation<Void, Never>)] = []

    public init(store: SnapshotStore) {
        self.store = store
        pruner = SnapshotPruner(store: store)
    }

    /// One root's snapshot files: all of them (newest first) and those beyond `keep` (R6).
    public struct Listing: Equatable, Sendable {
        public let snapshots: [SnapshotFile]
        public let old: [SnapshotFile]
    }

    /// Lists a root's snapshot files as a shared read: a prune cannot run between the listing and
    /// the queries that use it, and a listing queued behind a prune sees the pruned folder.
    public func listing(root: URL, keep: Int) async -> Listing {
        await acquire(write: false)
        defer { release(write: false) }
        return Listing(snapshots: (try? store.snapshots(root: root)) ?? [],
                       old: (try? store.retentionCandidates(root: root, keep: keep)) ?? [])
    }

    /// Size of all the app's snapshot files (Settings), as a shared read.
    public func totalBytes() async -> UInt64 {
        await acquire(write: false)
        defer { release(write: false) }
        return (try? store.totalBytes()) ?? 0
    }

    /// Runs `body` (a disky query over snapshot files) while no prune runs.
    public func read<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        await acquire(write: false)
        defer { release(write: false) }
        return try await body()
    }

    /// Deletes the old snapshot files of `root` (R6) while no query reads.
    public func prune(_ files: [SnapshotFile], root: URL) async -> [Result<SnapshotFile, PruneError>] {
        await acquire(write: true)
        defer { release(write: true) }
        return pruner.prune(files, root: root)
    }

    private func canRun(write: Bool) -> Bool { write ? readers == 0 && !writing : !writing }

    private func acquire(write: Bool) async {
        if queue.isEmpty, canRun(write: write) {
            take(write: write)
            return
        }
        await withCheckedContinuation { queue.append((write, $0)) }
    }

    private func take(write: Bool) {
        if write { writing = true } else { readers += 1 }
    }

    private func release(write: Bool) {
        if write { writing = false } else { readers -= 1 }
        while let next = queue.first, canRun(write: next.write) {
            queue.removeFirst()
            take(write: next.write)
            next.resume.resume()
        }
    }
}
