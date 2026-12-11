import Foundation

/// One scan root of a disk with the snapshots the tabs read.
public struct RootSnapshots: Equatable, Sendable {
    public let root: URL
    public let newest: SnapshotFile?
    public let previous: SnapshotFile?
    /// Foreign mount points inside the root (R3a): every result leaves them out.
    public let excluding: [String]

    public init(root: URL, newest: SnapshotFile?, previous: SnapshotFile?, excluding: [String]) {
        self.root = root
        self.newest = newest
        self.previous = previous
        self.excluding = excluding
    }

    /// Days between the previous and the newest snapshot, nil when there is no pair.
    public var daysBetween: Double? {
        guard let newest, let previous else { return nil }
        return newest.date.timeIntervalSince(previous.date) / 86_400
    }
}

/// What the tabs show for the selected disk: its roots and their snapshots. Equatable, so a view
/// reloads (`.task(id:)`) exactly when a scan or a settings change alters it.
public struct DiskContext: Equatable, Sendable {
    public let diskKey: String
    public let diskName: String
    public let roots: [RootSnapshots]
    /// Size on disk (Settings): part of the context, so a change reloads every result read with it.
    public let physical: Bool

    public init(diskKey: String, diskName: String, roots: [RootSnapshots], physical: Bool = true) {
        self.diskKey = diskKey
        self.diskName = diskName
        self.roots = roots
        self.physical = physical
    }

    /// Roots that have been scanned.
    public var scanned: [RootSnapshots] { roots.filter { $0.newest != nil } }
    public var hasScan: Bool { !scanned.isEmpty }
    /// Roots with two snapshots (Growth).
    public var comparable: [RootSnapshots] { roots.filter { $0.newest != nil && $0.previous != nil } }

    /// The oldest of the newest snapshots: how old the tabs' data is at worst.
    public var oldestDate: Date? { scanned.compactMap { $0.newest?.date }.min() }

    /// The root a path belongs to (the deepest one when roots nest).
    public func root(containing path: String) -> RootSnapshots? {
        roots.filter { Self.contains($0.root.path, path) }.max { $0.root.path.count < $1.root.path.count }
    }

    static func contains(_ folder: String, _ path: String) -> Bool {
        folder == "/" || path == folder || path.hasPrefix(folder + "/")
    }

    /// Snapshot files the context reads.
    var snapshotURLs: Set<URL> {
        Set(roots.flatMap { [$0.newest?.url, $0.previous?.url] }.compactMap { $0 })
    }
}
