import Darwin
import Foundation
import Observation

/// The Search tab: names in the newest snapshot of each scan root of the disk (S1–S9), optionally
/// narrowed to a folder. Data is the scan, not the live disk; an item gone since is marked.
@MainActor
@Observable
public final class SearchModel {
    public struct Row: Identifiable, Equatable, Sendable {
        public let path: String
        /// nil for a folder (a snapshot does not hold a folder's size).
        public let size: UInt64?
        public let modified: Date?
        public let isDirectory: Bool
        /// Not on disk any more (`lstat` fails): removed or moved since the scan.
        public let isGone: Bool
        public var id: String { path }
        public var name: String { (path as NSString).lastPathComponent }
        public var parent: String { (path as NSString).deletingLastPathComponent }
    }

    /// Why there are no results to show for the query.
    public enum Notice: Equatable, Sendable {
        /// Fewer than 2 characters and no glob.
        case typeMore
        /// A term with `/`: names never hold one.
        case slash
        /// The folder is not inside a scanned root of the disk.
        case scopeOutside
    }

    /// A folder the search is narrowed to, on one disk.
    public struct Scope: Equatable, Sendable {
        public let diskKey: String
        public let path: String
        public var name: String { path == "/" ? "/" : (path as NSString).lastPathComponent }
    }

    public static let shown = 200
    static let debounce: Duration = .milliseconds(350)
    static let recentCount = 5

    /// The search field.
    public var text = ""
    public private(set) var scope: Scope?
    /// Folders searched in before, newest first.
    public private(set) var recent: [Scope] = []
    public private(set) var rows: [Row] = []
    /// More matched than `shown`.
    public private(set) var hasMore = false
    public private(set) var isLoading = false
    public private(set) var error: String?
    public private(set) var notice: Notice?

    @ObservationIgnored private let queries: @MainActor () -> (any SnapshotQuerying)?
    @ObservationIgnored private let exists: @Sendable (String) -> Bool
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var generation = 0
    /// What `rows` were found for; the same input again (the popover reopened) runs nothing.
    @ObservationIgnored private var shownKey: Key?

    struct Key: Equatable {
        let context: DiskContext
        let text: String
        let scope: String?
        let preferences: SearchPreferences
    }

    init(queries: @escaping @MainActor () -> (any SnapshotQuerying)?,
         exists: @escaping @Sendable (String) -> Bool = SearchModel.onDisk,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.queries = queries
        self.exists = exists
        self.sleep = sleep
    }

    nonisolated static func onDisk(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    // MARK: - Scope

    /// The folder searched on `diskKey`; nil = the whole disk.
    public func scopePath(for diskKey: String) -> String? {
        scope?.diskKey == diskKey ? scope?.path : nil
    }

    /// Recent folders of `diskKey`, the current one left out.
    public func recentScopes(for diskKey: String) -> [Scope] {
        recent.filter { $0.diskKey == diskKey && $0 != scope }
    }

    /// Narrows the search to `path` on `diskKey` (nil = the whole disk again).
    public func setScope(_ path: String?, diskKey: String) {
        guard let path else {
            if scope?.diskKey == diskKey { scope = nil }
            return
        }
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") { trimmed.removeLast() }
        let new = Scope(diskKey: diskKey, path: trimmed)
        scope = new
        recent.removeAll { $0 == new }
        recent.insert(new, at: 0)
        if recent.count > Self.recentCount { recent.removeLast(recent.count - Self.recentCount) }
    }

    /// Where to search in each snapshot: the scope inside a root, a whole root inside the scope.
    static func targets(scope: String?, context: DiskContext) -> [(snapshot: URL, folder: String, excluding: [String])] {
        context.scanned.compactMap { root in
            guard let snapshot = root.newest else { return nil }
            let path = root.root.path
            guard let scope else { return (snapshot.url, path, root.excluding) }
            if DiskContext.contains(path, scope) { return (snapshot.url, scope, root.excluding) }
            if DiskContext.contains(scope, path) { return (snapshot.url, path, root.excluding) }
            return nil
        }
    }

    // MARK: - Search

    /// Runs the query of the field for the disk. A changed text waits `debounce` first; a newer run
    /// (or the view going away) cancels this one, the disky process included.
    public func run(_ context: DiskContext, preferences: SearchPreferences) async {
        let scopePath = scopePath(for: context.diskKey)
        let key = Key(context: context, text: text, scope: scopePath, preferences: preferences)
        guard key != shownKey else { return }
        let typing = shownKey.map { $0.text != text && $0.context.diskKey == context.diskKey } ?? false
        generation += 1
        let mine = generation

        let terms = SearchTerm.parse(text)
        let targets = Self.targets(scope: scopePath, context: context)
        var notice: Notice?
        if terms.isEmpty {
            notice = nil
        } else if !terms.allSatisfy(\.isValid) {
            notice = .slash
        } else if !SearchTerm.isSearchable(terms) {
            notice = .typeMore
        } else if context.hasScan && targets.isEmpty {
            notice = .scopeOutside
        }
        guard !terms.isEmpty, notice == nil, context.hasScan else {
            show([], more: false, notice: notice, error: nil, key: key)
            return
        }
        // disky not found yet: nothing is remembered, so the search runs once it is.
        guard let queries = queries() else {
            show([], more: false, notice: nil, error: nil, key: nil)
            return
        }

        if typing {
            do { try await sleep(Self.debounce) } catch { return }
            guard mine == generation else { return }
        }
        isLoading = true
        do {
            var found: [SearchRow] = []
            var more = false
            for target in targets {
                let rows = try await queries.search(
                    snapshot: target.snapshot, folder: target.folder, excluding: target.excluding, terms: terms,
                    caseSensitive: preferences.caseSensitive, kind: preferences.kind, sort: preferences.sort,
                    limit: Self.shown + 1)
                more = more || rows.count > Self.shown
                found += rows
            }
            found.sort(by: preferences.sort.before)
            more = more || found.count > Self.shown
            let top = Array(found.prefix(Self.shown))
            let exists = exists
            let gone = await Task.detached { top.map { !exists($0.path) } }.value
            guard mine == generation else { return }
            let rows = zip(top, gone).map { row, gone in
                Row(path: row.path, size: row.isDir ? nil : row.bytes.value,
                    modified: row.mtime.map { Date(timeIntervalSince1970: TimeInterval($0.value)) },
                    isDirectory: row.isDir, isGone: gone)
            }
            show(rows, more: more, notice: nil, error: nil, key: key)
        } catch {
            guard mine == generation else { return }
            if isCancellation(error) {
                isLoading = false
                return
            }
            show([], more: false, notice: nil, error: describe(error), key: key)
        }
    }

    private func show(_ rows: [Row], more: Bool, notice: Notice?, error: String?, key: Key?) {
        self.rows = rows
        hasMore = more
        self.notice = notice
        self.error = error
        shownKey = key
        isLoading = false
    }
}
