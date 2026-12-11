import Foundation
import Observation

/// Tab 3: the largest files of the disk, merged across its scan roots.
@MainActor
@Observable
public final class FilesModel {
    public struct Row: Identifiable, Equatable, Sendable {
        public let path: String
        public let size: UInt64
        public let modified: Date?
        public var id: String { path }
        public var name: String { (path as NSString).lastPathComponent }
        public var parent: String { (path as NSString).deletingLastPathComponent }
    }

    public static let count = 15

    public private(set) var rows: [Row] = []
    public private(set) var isLoading = false
    public private(set) var error: String?

    @ObservationIgnored private let queries: @MainActor () -> (any SnapshotQuerying)?
    @ObservationIgnored private var generation = 0

    init(queries: @escaping @MainActor () -> (any SnapshotQuerying)?) { self.queries = queries }

    public func load(_ context: DiskContext) async {
        generation += 1
        let mine = generation
        guard context.hasScan, let queries = queries() else {
            rows = []
            error = nil
            return
        }
        isLoading = true
        do {
            var all: [TopFileRow] = []
            for root in context.scanned {
                guard let snapshot = root.newest else { continue }
                all += try await queries.topFiles(snapshot: snapshot.url, root: root.root.path,
                                                  excluding: root.excluding, limit: Self.count)
            }
            guard mine == generation else { return }
            rows = all.sorted { ($0.size.value, $1.path) > ($1.size.value, $0.path) }.prefix(Self.count).map {
                Row(path: $0.path, size: $0.size.value, modified: $0.mtime.map { Date(timeIntervalSince1970: TimeInterval($0.value)) })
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

/// Tab 4: the extensions that take the most space, merged across the disk's scan roots.
@MainActor
@Observable
public final class TypesModel {
    public struct Row: Identifiable, Equatable, Sendable {
        /// `DiskQuery.noExtension` for files without one.
        public let ext: String
        public let files: UInt64
        public let bytes: UInt64
        public let share: Double
        public var id: String { ext }
        public var hasExtension: Bool { ext != DiskQuery.noExtension }
    }

    public static let count = 12
    /// Per root: every extension (their number is small), so the sum is exact and the top 12 is the global one.
    static let perRoot = 100_000

    public private(set) var rows: [Row] = []
    public private(set) var isLoading = false
    public private(set) var error: String?

    @ObservationIgnored private let queries: @MainActor () -> (any SnapshotQuerying)?
    @ObservationIgnored private var generation = 0

    init(queries: @escaping @MainActor () -> (any SnapshotQuerying)?) { self.queries = queries }

    public func load(_ context: DiskContext) async {
        generation += 1
        let mine = generation
        guard context.hasScan, let queries = queries() else {
            rows = []
            error = nil
            return
        }
        isLoading = true
        do {
            var sums: [String: (files: UInt64, bytes: UInt64)] = [:]
            for root in context.scanned {
                guard let snapshot = root.newest else { continue }
                for row in try await queries.extensions(snapshot: snapshot.url, root: root.root.path,
                                                        excluding: root.excluding, limit: Self.perRoot) {
                    let old = sums[row.ext] ?? (0, 0)
                    sums[row.ext] = (old.files + row.files.value, old.bytes + row.bytes.value)
                }
            }
            guard mine == generation else { return }
            let top = sums.map { (ext: $0.key, files: $0.value.files, bytes: $0.value.bytes) }
                .sorted { ($0.bytes, $1.ext) > ($1.bytes, $0.ext) }.prefix(Self.count)
            let largest = Double(top.first?.bytes ?? 0)
            rows = top.map { Row(ext: $0.ext, files: $0.files, bytes: $0.bytes, share: largest > 0 ? Double($0.bytes) / largest : 0) }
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
