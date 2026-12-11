import Foundation
import Observation

/// `children` results per snapshot, folder, foreign-mount list and size mode (one query per level,
/// R2). A new scan brings new snapshot files, so entries of snapshots no tab reads any more are
/// dropped (`keep`).
@MainActor
final class ChildrenCache {
    /// Children fetched per level. A level that returns this many is incomplete.
    nonisolated static let fetchLimit = 10_000

    private struct Key: Hashable {
        let snapshot: URL
        let folder: String
        let excluding: [String]
        let physical: Bool
    }
    private var entries: [Key: [FolderChildRow]] = [:]

    func children(_ queries: any SnapshotQuerying, snapshot: URL, folder: String,
                  excluding: [String]) async throws -> [FolderChildRow] {
        let key = Key(snapshot: snapshot, folder: folder, excluding: excluding, physical: queries.physical)
        if let hit = entries[key] { return hit }
        let rows = try await queries.children(snapshot: snapshot, folder: folder, excluding: excluding, limit: Self.fetchLimit)
        entries[key] = rows
        return rows
    }

    func keep(_ snapshots: Set<URL>) {
        entries = entries.filter { snapshots.contains($0.key.snapshot) }
    }
}

/// Tab 2: the cumulative size of the folders of the disk's scan roots, largest first, with a
/// drill-down (one `children` query per level) and a breadcrumb back.
@MainActor
@Observable
public final class FoldersModel {
    public struct Row: Identifiable, Equatable, Sendable {
        public let path: String
        public let bytes: UInt64
        public let files: UInt64
        public let isDirectory: Bool
        /// Size relative to the largest row of the level, 0…1.
        public let share: Double
        public var id: String { path }
        public var name: String { (path as NSString).lastPathComponent }
    }

    /// Rows listed; the rest of a long level is counted in `hiddenCount`.
    static let shown = 200

    public private(set) var rows: [Row] = []
    /// The folders drilled into, outermost first; empty = the top level (the roots' children).
    public private(set) var stack: [String] = []
    public private(set) var isLoading = false
    public private(set) var error: String?
    /// Items of the level beyond the rows listed ("N more items not shown"); a lower bound when `hiddenIsLowerBound`.
    public private(set) var hiddenCount = 0
    public private(set) var hiddenIsLowerBound = false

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
        if let folder = stack.last, context.root(containing: folder)?.newest == nil { stack = [] }
        await reload()
    }

    public func open(_ row: Row) async {
        guard row.isDirectory else { return }
        stack.append(row.path)
        await reload()
    }

    /// `depth` 0 = the top level; the breadcrumb's n-th crumb goes to depth n.
    public func up(to depth: Int) async {
        guard depth < stack.count else { return }
        stack = Array(stack.prefix(depth))
        await reload()
    }

    private func reload() async {
        generation += 1
        let mine = generation
        guard let context, context.hasScan, let queries = queries() else {
            rows = []
            hiddenCount = 0
            error = nil
            isLoading = false
            return
        }
        isLoading = true
        do {
            var children: [FolderChildRow] = []
            var truncated = false
            if let folder = stack.last {
                if let root = context.root(containing: folder), let snapshot = root.newest {
                    children = try await cache.children(queries, snapshot: snapshot.url, folder: folder, excluding: root.excluding)
                    truncated = children.count >= ChildrenCache.fetchLimit
                }
            } else {
                for root in context.scanned {
                    guard let snapshot = root.newest else { continue }
                    let level = try await cache.children(queries, snapshot: snapshot.url, folder: root.root.path, excluding: root.excluding)
                    truncated = truncated || level.count >= ChildrenCache.fetchLimit
                    children += level
                }
            }
            children.sort { ($0.bytes.value, $1.path) > ($1.bytes.value, $0.path) }
            guard mine == generation else { return }
            hiddenCount = max(0, children.count - Self.shown)
            hiddenIsLowerBound = truncated
            let listed = Array(children.prefix(Self.shown))
            let largest = Double(listed.first?.bytes.value ?? 0)
            rows = listed.map {
                Row(path: $0.path, bytes: $0.bytes.value, files: $0.files.value, isDirectory: $0.isDirectory,
                    share: largest > 0 ? Double($0.bytes.value) / largest : 0)
            }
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
