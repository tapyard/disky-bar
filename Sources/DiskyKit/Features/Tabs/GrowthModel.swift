import Foundation
import Observation

public struct GrowthRow: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable, Equatable { case new, gone, grew, shrank }

    public let path: String
    public let kind: Kind
    public let newBytes: UInt64
    public let oldBytes: UInt64
    public let isDirectory: Bool
    /// Bytes per day between the two snapshots; nil when they are less than an hour apart.
    public let ratePerDay: Double?
    public var delta: Int64 { Int64(clamping: newBytes) - Int64(clamping: oldBytes) }
    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

/// The per-folder diff of two `children` results (R2 Growth): sizes are compared in Swift, so a
/// sparse file's physical growth shows (`disky growth` only sums logical sizes).
public enum GrowthDiff {
    /// Unchanged folders are left out; largest growth first, the largest shrinkage last. A level that
    /// was cut off at the query limit (`newTruncated` / `oldTruncated`) lacks its smallest folders, so
    /// a path missing from it proves nothing: it is left out instead of shown as new or gone.
    public static func diff(new: [FolderChildRow], old: [FolderChildRow], days: Double?,
                            newTruncated: Bool = false, oldTruncated: Bool = false) -> [GrowthRow] {
        let oldByPath = Dictionary(old.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let rate: (Int64) -> Double? = { delta in
            guard let days, days >= 1.0 / 24 else { return nil }
            return Double(delta) / days
        }
        var rows: [GrowthRow] = []
        for n in new {
            let before = oldByPath[n.path]?.bytes.value
            let delta = Int64(clamping: n.bytes.value) - Int64(clamping: before ?? 0)
            guard before == nil ? !oldTruncated : delta != 0 else { continue }
            rows.append(GrowthRow(path: n.path, kind: before == nil ? .new : delta > 0 ? .grew : .shrank,
                                  newBytes: n.bytes.value, oldBytes: before ?? 0, isDirectory: n.isDirectory,
                                  ratePerDay: rate(delta)))
        }
        let present = Set(new.map(\.path))
        for o in old where !present.contains(o.path) && !newTruncated {
            rows.append(GrowthRow(path: o.path, kind: .gone, newBytes: 0, oldBytes: o.bytes.value,
                                  isDirectory: o.isDirectory, ratePerDay: rate(-Int64(clamping: o.bytes.value))))
        }
        return rows.sorted { ($0.delta, $1.path) > ($1.delta, $0.path) }
    }
}

/// Tab 5: what grew between the latest and the previous snapshot of each scan root, folder by
/// folder with the same drill-down as Folders.
@MainActor
@Observable
public final class GrowthModel {
    nonisolated static let limit = ChildrenCache.fetchLimit

    public private(set) var rows: [GrowthRow] = []
    public private(set) var stack: [String] = []
    public private(set) var isLoading = false
    public private(set) var error: String?
    /// No root has two snapshots yet.
    public private(set) var needsTwoScans = false
    /// A level had more folders than were compared; some changes may be missing.
    public private(set) var isIncomplete = false

    @ObservationIgnored private let queries: @MainActor () -> (any SnapshotQuerying)?
    @ObservationIgnored private let cache: ChildrenCache
    @ObservationIgnored private var context: DiskContext?
    @ObservationIgnored private var generation = 0

    init(queries: @escaping @MainActor () -> (any SnapshotQuerying)?, cache: ChildrenCache) {
        self.queries = queries
        self.cache = cache
    }

    public func load(_ context: DiskContext) async {
        if self.context?.diskKey != context.diskKey { stack = [] }
        self.context = context
        cache.keep(context.snapshotURLs)
        if let folder = stack.last, context.root(containing: folder).flatMap({ $0.previous }) == nil { stack = [] }
        await reload()
    }

    public func open(_ row: GrowthRow) async {
        guard row.isDirectory, row.kind != .gone else { return }
        stack.append(row.path)
        await reload()
    }

    public func up(to depth: Int) async {
        guard depth < stack.count else { return }
        stack = Array(stack.prefix(depth))
        await reload()
    }

    private func reload() async {
        generation += 1
        let mine = generation
        guard let context else { return }
        needsTwoScans = context.comparable.isEmpty
        guard !needsTwoScans, let queries = queries() else {
            rows = []
            error = nil
            isLoading = false
            return
        }
        isLoading = true
        do {
            var result: [GrowthRow] = []
            var incomplete = false
            let targets: [(root: RootSnapshots, folder: String)] = stack.last.map { folder in
                context.root(containing: folder).map { [($0, folder)] } ?? []
            } ?? context.comparable.map { ($0, $0.root.path) }
            for (root, folder) in targets {
                guard let new = root.newest, let old = root.previous else { continue }
                let newRows = try await cache.children(queries, snapshot: new.url, folder: folder, excluding: root.excluding)
                let oldRows = try await cache.children(queries, snapshot: old.url, folder: folder, excluding: root.excluding)
                let newCut = newRows.count >= Self.limit, oldCut = oldRows.count >= Self.limit
                incomplete = incomplete || newCut || oldCut
                result += GrowthDiff.diff(new: newRows, old: oldRows, days: root.daysBetween, newTruncated: newCut, oldTruncated: oldCut)
            }
            guard mine == generation else { return }
            rows = result.sorted { ($0.delta, $1.path) > ($1.delta, $0.path) }
            isIncomplete = incomplete
            error = nil
        } catch {
            guard mine == generation else { return }
            if isCancellation(error) { isLoading = false; return }
            rows = []
            self.error = describe(error)
        }
        isLoading = false
    }
}
