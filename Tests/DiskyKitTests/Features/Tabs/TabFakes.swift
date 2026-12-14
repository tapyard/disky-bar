import Foundation
import os
@testable import DiskyKit

/// Answers the tab models from memory and counts what was asked. Keys use the snapshot's file name.
final class FakeQueries: SnapshotQuerying, @unchecked Sendable {
    private let physicalFlag = OSAllocatedUnfairLock(initialState: true)
    var physical: Bool { physicalFlag.withLock { $0 } }
    func setPhysical(_ on: Bool) { physicalFlag.withLock { $0 = on } }
    private struct State {
        var children: [String: [FolderChildRow]] = [:]
        var topFiles: [String: [TopFileRow]] = [:]
        var extensions: [String: [ExtensionRow]] = [:]
        var totals: [String: UInt64] = [:]
        var cleanup: [String: [CleanupHit]] = [:]
        var targets: [CleanupTarget] = []
        var search: [String: [SearchRow]] = [:]
        var searchCalls: [SearchCall] = []
        var searchDelay: Duration?
        var childCalls: [String] = []
        var excluding: [[String]] = []
        var failure: DiskyError?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func setChildren(_ snapshot: String, _ folder: String, _ rows: [FolderChildRow]) { state.withLock { $0.children["\(snapshot)|\(folder)"] = rows } }
    func setTopFiles(_ snapshot: String, _ rows: [TopFileRow]) { state.withLock { $0.topFiles[snapshot] = rows } }
    func setExtensions(_ snapshot: String, _ rows: [ExtensionRow]) { state.withLock { $0.extensions[snapshot] = rows } }
    func setTotal(_ snapshot: String, _ bytes: UInt64) { state.withLock { $0.totals[snapshot] = bytes } }
    func setCleanup(_ snapshot: String, _ hits: [CleanupHit]) { state.withLock { $0.cleanup[snapshot] = hits } }
    func setTargets(_ targets: [CleanupTarget]) { state.withLock { $0.targets = targets } }
    func setSearch(_ snapshot: String, _ rows: [SearchRow]) { state.withLock { $0.search[snapshot] = rows } }
    func setSearchDelay(_ delay: Duration?) { state.withLock { $0.searchDelay = delay } }
    var searchCalls: [SearchCall] { state.withLock { $0.searchCalls } }
    func fail(with error: DiskyError?) { state.withLock { $0.failure = error } }
    var childCalls: [String] { state.withLock { $0.childCalls } }
    var excludings: [[String]] { state.withLock { $0.excluding } }

    private func check() throws { if let error = state.withLock({ $0.failure }) { throw error } }

    func children(snapshot: URL, folder: String, excluding: [String], limit: Int) async throws -> [FolderChildRow] {
        try check()
        let key = "\(snapshot.snapName)|\(folder)"
        return state.withLock { s in
            s.childCalls.append(key)
            s.excluding.append(excluding)
            return s.children[key] ?? []
        }
    }
    func topFiles(snapshot: URL, root: String, excluding: [String], limit: Int) async throws -> [TopFileRow] {
        try check()
        return state.withLock { s in s.excluding.append(excluding); return Array((s.topFiles[snapshot.snapName] ?? []).prefix(limit)) }
    }
    func extensions(snapshot: URL, root: String, excluding: [String], limit: Int) async throws -> [ExtensionRow] {
        try check()
        return state.withLock { Array(($0.extensions[snapshot.snapName] ?? []).prefix(limit)) }
    }
    func totals(snapshot: URL, root: String, excluding: [String]) async throws -> TotalsRow {
        try check()
        return TotalsRow(bytes: FlexUInt64(value: state.withLock { $0.totals[snapshot.snapName] ?? 0 }), files: FlexUInt64(value: 0))
    }
    func search(snapshot: URL, folder: String, excluding: [String], terms: [SearchTerm], caseSensitive: Bool,
                kind: SearchKind, sort: SearchSort, limit: Int) async throws -> [SearchRow] {
        try check()
        let call = SearchCall(snapshot: snapshot.snapName, folder: folder, excluding: excluding, terms: terms.map(\.text),
                              caseSensitive: caseSensitive, kind: kind, sort: sort, limit: limit)
        let delay = state.withLock { s in s.searchCalls.append(call); return s.searchDelay }
        if let delay { try await Task.sleep(for: delay) }
        // Like the statement: in `sort` order, at most `limit`.
        return state.withLock { Array(($0.search[snapshot.snapName] ?? []).sorted(by: sort.before).prefix(limit)) }
    }
    func cleanup(snapshot: URL, targets: [String], limit: Int) async throws -> CleanupReport {
        try check()
        return CleanupReport(records: state.withLock { Array(($0.cleanup[snapshot.snapName] ?? []).prefix(limit)) })
    }
    func cleanupTargets() async throws -> [CleanupTarget] { state.withLock { $0.targets } }
}

struct SearchCall: Equatable {
    let snapshot: String
    let folder: String
    let excluding: [String]
    let terms: [String]
    let caseSensitive: Bool
    let kind: SearchKind
    let sort: SearchSort
    let limit: Int
}

func child(_ path: String, _ bytes: UInt64, files: UInt64 = 1, dir: Bool = true) -> FolderChildRow {
    FolderChildRow(path: path, bytes: FlexUInt64(value: bytes), files: FlexUInt64(value: files), isDirectory: dir)
}

func snap(_ name: String, daysAgo: Double = 0, bytes: UInt64 = 1, now: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> SnapshotFile {
    SnapshotFile(url: URL(fileURLWithPath: "/snapshots/\(name).db"), date: now.addingTimeInterval(-daysAgo * 86_400), bytes: bytes)
}

func rootSnaps(_ path: String, newest: String?, previous: String? = nil, daysApart: Double = 1, excluding: [String] = []) -> RootSnapshots {
    RootSnapshots(root: URL(fileURLWithPath: path, isDirectory: true),
                  newest: newest.map { snap($0) }, previous: previous.map { snap($0, daysAgo: daysApart) }, excluding: excluding)
}

func context(_ roots: RootSnapshots...) -> DiskContext {
    DiskContext(diskKey: "disk", diskName: "Disk", roots: roots)
}

let GB: UInt64 = 1_000_000_000

extension URL {
    /// `/snapshots/a1.db` → `a1`
    var snapName: String { deletingPathExtension().lastPathComponent }
}
