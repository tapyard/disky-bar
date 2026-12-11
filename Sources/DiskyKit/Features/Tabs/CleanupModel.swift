import Foundation
import Observation

/// Tab 6: the cleanup candidates of `disky cleanup` (dry run) for the disk's scan roots, the
/// person's selection, and the move to the Trash (R5). Nothing is pre-checked; nothing is moved
/// before the confirmation sheet's button; the `Remover` re-checks every item on disk first.
@MainActor
@Observable
public final class CleanupModel {
    public struct Item: Identifiable, Hashable, Sendable {
        public let path: String
        public let category: String
        public let bytes: UInt64
        public let files: UInt64
        public let root: URL
        public let snapshotDate: Date
        public var id: String { path }
    }

    public struct Group: Identifiable, Equatable, Sendable {
        public let category: String
        public let items: [Item]
        public var totalBytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }
        public var id: String { category }
    }

    public enum Status: Equatable, Sendable {
        case moved
        /// Something else than the checked folder was moved: it is in the Trash, the person should look there.
        case changedDuringMove
        case notMoved(RemovalRejection)
        case failed(String)
    }

    public struct Outcome: Identifiable, Equatable, Sendable {
        public let path: String
        public let bytes: UInt64
        public let status: Status
        public var id: String { path }
    }

    public enum Sheet: Equatable, Sendable { case none, confirm, working, results }

    /// `disky cleanup --limit`: disky's default is 100.
    public static let hitLimit = 5000
    /// A snapshot older than this does not offer a removal (R5).
    public static let maxSnapshotAge: TimeInterval = 86_400

    public private(set) var groups: [Group] = []
    /// Roots whose dry run returned `hitLimit` hits: the list shows the largest ones only.
    public private(set) var cappedRoots: [URL] = []
    public private(set) var isLoading = false
    public private(set) var error: String?
    public private(set) var sheet: Sheet = .none
    public private(set) var outcomes: [Outcome] = []
    public private(set) var freedBytes: UInt64 = 0
    public var selected: Set<String> = []
    /// A selection (or an open confirmation) was dropped because the scans it came from changed.
    public private(set) var selectionOutdated = false

    @ObservationIgnored private let queries: @MainActor () -> (any SnapshotQuerying)?
    @ObservationIgnored private let makeRemover: @MainActor ([CleanupTarget]) -> Remover
    @ObservationIgnored private let clock: any WallClock
    /// Queues a scan of these roots of the disk.
    @ObservationIgnored private let rescan: @MainActor (String, [URL]) -> Void
    @ObservationIgnored private var targets: [CleanupTarget] = []
    @ObservationIgnored private var diskKey = ""
    @ObservationIgnored private var loadedFrom: LoadedFrom?
    @ObservationIgnored private var generation = 0

    init(queries: @escaping @MainActor () -> (any SnapshotQuerying)?,
         makeRemover: @escaping @MainActor ([CleanupTarget]) -> Remover,
         clock: any WallClock, rescan: @escaping @MainActor (String, [URL]) -> Void) {
        self.queries = queries
        self.makeRemover = makeRemover
        self.clock = clock
        self.rescan = rescan
    }

    private struct LoadedFrom: Equatable {
        let diskKey: String
        let snapshots: Set<URL>
        let categories: [String]
    }

    /// Called whenever the disk's snapshots or the enabled categories may have changed (also while a
    /// sheet covers the list). A checked item belongs to one dry run: when the scans, the disk or the
    /// categories change, nothing stays checked and an open confirmation is closed.
    public func noteContext(_ context: DiskContext, categories: [String]) {
        let now = LoadedFrom(diskKey: context.diskKey, snapshots: context.snapshotURLs, categories: categories)
        defer { loadedFrom = now }
        guard let before = loadedFrom, before != now, sheet != .working, sheet != .results else { return }
        if !selected.isEmpty || sheet == .confirm { selectionOutdated = true }
        selected = []
        if sheet == .confirm { sheet = .none }
    }

    /// No disk is selected any more (the last watched disk was unmounted): nothing stays checked and an
    /// open confirmation is closed, so a volume that later takes the same mount point cannot be reached
    /// through a selection made on the old one.
    public func noDiskSelected() {
        defer { loadedFrom = nil }
        guard sheet != .working, sheet != .results else { return }
        if !selected.isEmpty || sheet == .confirm { selectionOutdated = true }
        selected = []
        groups = []
        if sheet == .confirm { sheet = .none }
    }

    // MARK: - The list

    /// `categories`: the enabled categories (Settings); an empty list finds nothing.
    public func load(_ context: DiskContext, categories: [String]) async {
        generation += 1
        let mine = generation
        noteContext(context, categories: categories)
        diskKey = context.diskKey
        guard context.hasScan, let queries = queries() else {
            groups = []
            cappedRoots = []
            error = nil
            selected = []
            return
        }
        isLoading = true
        do {
            if targets.isEmpty { targets = try await queries.cleanupTargets() }
            var items: [Item] = []
            var capped: [URL] = []
            for root in context.scanned {
                guard let snapshot = root.newest else { continue }
                let report = try await queries.cleanup(snapshot: snapshot.url, targets: categories, limit: Self.hitLimit)
                if report.records.count >= Self.hitLimit { capped.append(root.root) }
                items += report.records.filter { !Self.isExcluded($0.path, by: root.excluding) }.map {
                    Item(path: $0.path, category: $0.category, bytes: $0.bytes, files: $0.files, root: root.root,
                         snapshotDate: snapshot.date)
                }
            }
            guard mine == generation else { return }
            var seen = Set<String>()
            items = items.filter { seen.insert($0.path).inserted }
            groups = Self.group(items, order: categories)
            cappedRoots = capped
            selected.formIntersection(seen)
            error = nil
        } catch {
            guard mine == generation else { return }
            if isCancellation(error) { isLoading = false; return }
            groups = []
            selected = []
            self.error = describe(error)
        }
        isLoading = false
    }

    /// R3a: hits on other disks (under a foreign mount point) are dropped.
    static func isExcluded(_ path: String, by mounts: [String]) -> Bool {
        mounts.contains { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    static func group(_ items: [Item], order: [String]) -> [Group] {
        Dictionary(grouping: items, by: \.category).map { category, items in
            Group(category: category, items: items.sorted { ($0.bytes, $1.path) > ($1.bytes, $0.path) })
        }
        .sorted { a, b in
            let i = order.firstIndex(of: a.category) ?? .max, j = order.firstIndex(of: b.category) ?? .max
            return (i, a.category) < (j, b.category)
        }
    }

    // MARK: - Selection

    public func toggle(_ item: Item) {
        selectionOutdated = false
        if selected.contains(item.path) { selected.remove(item.path) } else { selected.insert(item.path) }
    }

    public func isGroupSelected(_ group: Group) -> Bool {
        !group.items.isEmpty && group.items.allSatisfy { selected.contains($0.path) }
    }

    public func toggleGroup(_ group: Group) {
        selectionOutdated = false
        if isGroupSelected(group) { group.items.forEach { selected.remove($0.path) } } else { group.items.forEach { selected.insert($0.path) } }
    }

    public var selectedItems: [Item] { groups.flatMap(\.items).filter { selected.contains($0.path) } }
    public var selectedBytes: UInt64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    // MARK: - The confirmation sheet

    public func beginConfirm() {
        guard !selectedItems.isEmpty, sheet == .none else { return }
        sheet = .confirm
    }

    public func cancelSheet() {
        guard sheet != .working else { return }
        sheet = .none
        outcomes = []
    }

    /// The oldest snapshot among the selected items: how old the list the person checked is.
    public var snapshotDate: Date? { selectedItems.map(\.snapshotDate).min() }

    /// Roots of selected items whose snapshot is older than 24 h now.
    public var staleRoots: [URL] {
        let now = clock.now()
        var seen = Set<URL>()
        return selectedItems.filter { now.timeIntervalSince($0.snapshotDate) > Self.maxSnapshotAge }
            .map(\.root).filter { seen.insert($0).inserted }
    }

    public var isStale: Bool { !staleRoots.isEmpty }

    /// "Rescan this folder": the list is recomputed from a new snapshot and the person checks again.
    public func rescanStale() {
        rescan(diskKey, staleRoots)
        selected = []
        sheet = .none
    }

    /// "Rescan" after a move: the freed space shows in the next snapshot.
    public func rescanAfterMove() {
        rescan(diskKey, movedFromRoots)
        dismissResults()
    }

    /// The roots the last move took items from.
    @ObservationIgnored private var movedFromRoots: [URL] = []

    /// Moves the checked folders into the Trash of their own volume, one by one (R5b). Not offered
    /// for a stale snapshot; each item is re-checked on disk by the `Remover` first.
    public func confirm() async {
        guard sheet == .confirm, !isStale else { return }
        let items = selectedItems
        guard !items.isEmpty else { return }
        sheet = .working
        var seen = Set<URL>()
        movedFromRoots = items.map(\.root).filter { seen.insert($0).inserted }
        let candidates = items.map {
            RemovalCandidate(path: $0.path, category: $0.category, bytes: $0.bytes, scanRoot: $0.root,
                             snapshotDate: $0.snapshotDate)
        }
        let result = await makeRemover(targets).remove(candidates)
        let bytes = Dictionary(items.map { ($0.path, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        outcomes = result.map { outcome in
            switch outcome {
            case .trashed(let path, _): Outcome(path: path, bytes: bytes[path] ?? 0, status: .moved)
            case .changedDuringMove(let path, _): Outcome(path: path, bytes: bytes[path] ?? 0, status: .changedDuringMove)
            case .rejected(let path, let why): Outcome(path: path, bytes: bytes[path] ?? 0, status: .notMoved(why))
            case .failed(let path, let reason): Outcome(path: path, bytes: bytes[path] ?? 0, status: .failed(reason))
            }
        }
        freedBytes = outcomes.filter { $0.status == .moved }.reduce(0) { $0 + $1.bytes }
        let gone = Set(outcomes.filter { $0.status == .moved || $0.status == .changedDuringMove }.map(\.path))
        groups = groups.map { Group(category: $0.category, items: $0.items.filter { !gone.contains($0.path) }) }
            .filter { !$0.items.isEmpty }
        selected = []
        sheet = .results
    }

    public func dismissResults() {
        sheet = .none
        outcomes = []
        freedBytes = 0
    }
}
