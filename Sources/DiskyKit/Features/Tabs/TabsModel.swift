import Foundation
import Observation

/// The models behind the data tabs (Search, Folders, Files, Types, Growth, Cleanup), the Review
/// sheet and the Overview's "Scanned" line. Owned by `AppModel`, so what a tab loaded survives the
/// popover being closed and rebuilt.
@MainActor
@Observable
public final class TabsModel {
    public let search: SearchModel
    public let folders: FoldersModel
    public let files: FilesModel
    public let types: TypesModel
    public let growth: GrowthModel
    public let cleanup: CleanupModel
    public let review: ReviewModel
    /// Size of the scanned folders per disk key (the Overview's "X of Y used").
    public private(set) var scannedBytes: [String: UInt64] = [:]

    @ObservationIgnored private let queries: @MainActor () -> (any SnapshotQuerying)?
    @ObservationIgnored private var scannedFor: [String: DiskContext] = [:]

    init(queries: @escaping @MainActor () -> (any SnapshotQuerying)?, access: SnapshotAccess, store: SnapshotStore,
         clock: any WallClock, keep: @escaping @MainActor () -> Int,
         makeRemover: @escaping @MainActor ([CleanupTarget]) -> Remover,
         rescan: @escaping @MainActor (String, [URL]) -> Void,
         snapshotsChanged: @escaping @MainActor () async -> Void) {
        self.queries = queries
        let cache = ChildrenCache()
        search = SearchModel(queries: queries)
        folders = FoldersModel(queries: queries, cache: cache)
        growth = GrowthModel(queries: queries, cache: cache)
        files = FilesModel(queries: queries)
        types = TypesModel(queries: queries)
        cleanup = CleanupModel(queries: queries, makeRemover: makeRemover, clock: clock, rescan: rescan)
        review = ReviewModel(access: access, keep: keep, onChanged: snapshotsChanged)
    }

    /// The summed size of the disk's scanned folders, from the totals of each root's newest snapshot.
    public func refreshScanned(_ context: DiskContext) async {
        guard scannedFor[context.diskKey] != context else { return }
        guard context.hasScan, let queries = queries() else {
            scannedBytes[context.diskKey] = nil
            return
        }
        var sum: UInt64 = 0
        for root in context.scanned {
            guard let snapshot = root.newest,
                  let totals = try? await queries.totals(snapshot: snapshot.url, root: root.root.path, excluding: root.excluding)
            else { return }
            sum += totals.bytes.value
        }
        scannedFor[context.diskKey] = context
        scannedBytes[context.diskKey] = sum
    }
}
