import Foundation
import Observation

/// The snapshot Review sheet (R6): the old snapshot files of the disk's scan roots, deleted only
/// when the person presses Delete. Never the newest of a root; every deletion goes through
/// `SnapshotAccess`, which keeps queries off the files meanwhile.
@MainActor
@Observable
public final class ReviewModel {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let file: SnapshotFile
        public let root: URL
        public var id: String { file.url.path }
    }

    public private(set) var isOpen = false
    public private(set) var entries: [Entry] = []
    public private(set) var isWorking = false
    /// Files that could not be deleted, with the reason.
    public private(set) var failures: [String] = []
    public var selected: Set<String> = []

    @ObservationIgnored private let access: SnapshotAccess
    @ObservationIgnored private let keep: @MainActor () -> Int
    @ObservationIgnored private let onChanged: @MainActor () async -> Void
    @ObservationIgnored private var roots: [URL] = []

    init(access: SnapshotAccess, keep: @escaping @MainActor () -> Int,
         onChanged: @escaping @MainActor () async -> Void) {
        self.access = access
        self.keep = keep
        self.onChanged = onChanged
    }

    public func open(roots: [URL]) async {
        self.roots = roots
        failures = []
        await refresh()
        selected = Set(entries.map(\.id))
        isOpen = true
    }

    public func close() {
        guard !isWorking else { return }
        isOpen = false
    }

    private func refresh() async {
        var found: [Entry] = []
        for root in roots {
            found += await access.listing(root: root, keep: keep()).old.map { Entry(file: $0, root: root) }
        }
        entries = found
    }

    public var selectedEntries: [Entry] { entries.filter { selected.contains($0.id) } }
    public var selectedBytes: UInt64 { selectedEntries.reduce(0) { $0 + $1.file.bytes } }

    public func toggle(_ entry: Entry) {
        if selected.contains(entry.id) { selected.remove(entry.id) } else { selected.insert(entry.id) }
    }

    public func delete() async {
        guard !isWorking else { return }
        let chosen = selectedEntries
        guard !chosen.isEmpty else { return }
        isWorking = true
        failures = []
        for root in roots {
            let files = chosen.filter { $0.root == root }.map(\.file)
            guard !files.isEmpty else { continue }
            for result in await access.prune(files, root: root) {
                if case .failure(let error) = result { failures.append(String(describing: error)) }
            }
        }
        isWorking = false
        await refresh()
        selected.formIntersection(entries.map(\.id))
        await onChanged()
        if entries.isEmpty && failures.isEmpty { isOpen = false }
    }
}
