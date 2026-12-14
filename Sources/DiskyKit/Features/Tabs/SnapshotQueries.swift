import Foundation

/// What the tab models ask of a snapshot. The real one runs `DiskQuery` statements and
/// `disky cleanup` through `SnapshotAccess`; tests answer from memory.
public protocol SnapshotQuerying: Sendable {
    /// Size on disk rather than logical size: results of the two differ, so caches key on it.
    var physical: Bool { get }
    func children(snapshot: URL, folder: String, excluding: [String], limit: Int) async throws -> [FolderChildRow]
    func topFiles(snapshot: URL, root: String, excluding: [String], limit: Int) async throws -> [TopFileRow]
    func extensions(snapshot: URL, root: String, excluding: [String], limit: Int) async throws -> [ExtensionRow]
    func totals(snapshot: URL, root: String, excluding: [String]) async throws -> TotalsRow
    func search(snapshot: URL, folder: String, excluding: [String], terms: [SearchTerm], caseSensitive: Bool,
                kind: SearchKind, sort: SearchSort, limit: Int) async throws -> [SearchRow]
    /// Dry run (R5).
    func cleanup(snapshot: URL, targets: [String], limit: Int) async throws -> CleanupReport
    func cleanupTargets() async throws -> [CleanupTarget]
}

public struct DiskySnapshotQueries: SnapshotQuerying {
    private let client: DiskyClient
    private let access: SnapshotAccess
    public let physical: Bool

    public init(client: DiskyClient, access: SnapshotAccess, physical: Bool) {
        self.client = client
        self.access = access
        self.physical = physical
    }

    public func children(snapshot: URL, folder: String, excluding: [String], limit: Int) async throws -> [FolderChildRow] {
        let sql = try DiskQuery.children(of: folder, excluding: excluding, physical: physical, limit: limit)
        return try await read(snapshot, sql, limit, FolderChildRow.self)
    }

    public func topFiles(snapshot: URL, root: String, excluding: [String], limit: Int) async throws -> [TopFileRow] {
        let sql = try DiskQuery.topFiles(under: root, excluding: excluding, physical: physical, limit: limit)
        return try await read(snapshot, sql, limit, TopFileRow.self)
    }

    public func extensions(snapshot: URL, root: String, excluding: [String], limit: Int) async throws -> [ExtensionRow] {
        let sql = try DiskQuery.extensions(under: root, excluding: excluding, physical: physical, limit: limit)
        return try await read(snapshot, sql, limit, ExtensionRow.self)
    }

    public func totals(snapshot: URL, root: String, excluding: [String]) async throws -> TotalsRow {
        let sql = try DiskQuery.totals(under: root, excluding: excluding, physical: physical)
        let rows = try await read(snapshot, sql, 1, TotalsRow.self)
        return rows.first ?? TotalsRow(bytes: FlexUInt64(value: 0), files: FlexUInt64(value: 0))
    }

    public func search(snapshot: URL, folder: String, excluding: [String], terms: [SearchTerm], caseSensitive: Bool,
                       kind: SearchKind, sort: SearchSort, limit: Int) async throws -> [SearchRow] {
        let sql = try DiskQuery.search(under: folder, excluding: excluding, physical: physical, terms: terms,
                                       caseSensitive: caseSensitive, kind: kind, sort: sort, limit: limit)
        return try await read(snapshot, sql, limit, SearchRow.self)
    }

    public func cleanup(snapshot: URL, targets: [String], limit: Int) async throws -> CleanupReport {
        let client = client
        return try await access.read { try await client.cleanup(snapshot, targets: targets, limit: limit) }
    }

    public func cleanupTargets() async throws -> [CleanupTarget] {
        try await client.cleanupTargets()
    }

    private func read<Row: Decodable & Sendable>(_ snapshot: URL, _ sql: SafeSQL, _ limit: Int,
                                                 _ type: Row.Type) async throws -> [Row] {
        let client = client
        return try await access.read { try await client.query(snapshot, sql, limit: limit, as: type) }
    }
}

/// A short, plain description of a failure for a banner.
func describe(_ error: any Error) -> String {
    if let error = error as? DiskyError {
        return error.detail.isEmpty ? error.title : "\(error.title): \(error.detail)"
    }
    return error.localizedDescription
}

/// A load that ended because its view went away (the task was cancelled) is not a failure to show.
func isCancellation(_ error: any Error) -> Bool {
    error is CancellationError || (error as? DiskyError)?.kind == .cancelled
}
