import Foundation

public struct GrowthAlertResult: Equatable, Sendable {
    /// Growth of the disk's scanned total since the previous snapshots.
    public let diskDelta: Int64
    /// When the previous snapshot of the root that grew most was taken.
    public let since: Date
    /// The folder the growth is traced to; nil when no folder grew at the first level.
    public let folder: String?
    public let folderDelta: Int64
}

/// R10: after a scan, did the disk's scanned total grow by more than the threshold, and where.
public enum GrowthAlert {
    /// The most the descent goes down from the root (levels of folders).
    static let maxDepth = 4

    /// nil when nothing grew above `threshold`, or no root has two snapshots.
    public static func evaluate(_ context: DiskContext, queries: any SnapshotQuerying,
                                threshold: UInt64) async throws -> GrowthAlertResult? {
        var total: Int64 = 0
        var best: (root: RootSnapshots, delta: Int64)?
        for root in context.comparable {
            guard let new = root.newest, let old = root.previous else { continue }
            let after = try await queries.totals(snapshot: new.url, root: root.root.path, excluding: root.excluding).bytes.value
            let before = try await queries.totals(snapshot: old.url, root: root.root.path, excluding: root.excluding).bytes.value
            let delta = Int64(clamping: after) - Int64(clamping: before)
            total += delta
            if delta > (best?.delta ?? 0) { best = (root, delta) }
        }
        guard total > Int64(clamping: threshold), let best, let new = best.root.newest, let old = best.root.previous else { return nil }
        let top = try await topGrower(root: best.root.root.path) { folder in
            let rows = try await queries.children(snapshot: new.url, folder: folder, excluding: best.root.excluding, limit: GrowthModel.limit)
            let before = try await queries.children(snapshot: old.url, folder: folder, excluding: best.root.excluding, limit: GrowthModel.limit)
            return GrowthDiff.diff(new: rows, old: before, days: nil, newTruncated: rows.count >= GrowthModel.limit,
                                   oldTruncated: before.count >= GrowthModel.limit)
        }
        return GrowthAlertResult(diskDelta: total, since: old.date, folder: top?.path, folderDelta: top?.delta ?? 0)
    }

    /// From the root, always one level down into the child with the largest positive delta, then on
    /// while that child holds at least half of its parent's delta, at most `maxDepth` levels.
    /// nil when no child of the root grew. `diff` gives a folder's children, changed ones only.
    static func topGrower(root: String, diff: (String) async throws -> [GrowthRow]) async throws -> (path: String, delta: Int64)? {
        func largest(in folder: String) async throws -> GrowthRow? {
            try await diff(folder).filter { $0.delta > 0 }.max { ($0.delta, $1.path) < ($1.delta, $0.path) }
        }
        guard var current = try await largest(in: root) else { return nil }
        var depth = 1
        while depth < maxDepth, current.isDirectory, let child = try await largest(in: current.path),
              child.delta * 2 >= current.delta {
            current = child
            depth += 1
        }
        return (current.path, current.delta)
    }
}
