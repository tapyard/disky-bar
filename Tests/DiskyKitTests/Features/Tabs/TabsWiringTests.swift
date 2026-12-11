import Foundation
import Testing
@testable import DiskyKit

@MainActor
@Suite struct TabsWiringTests {
    @Test func theContextHasTheRootsSnapshotsAndTheForeignMountsInsideEachRoot() async throws {
        let rig = try ModelRig(runner: ScriptedRunner())
        let model = rig.model()
        model.refreshDisks()
        let files = try seedSnapshots(rig.store, root: Mac.home, count: 3)
        await model.refreshRootInfo()
        let hd = Mac.entry("HD", in: model.entries)
        let ctx = model.context(for: hd)
        #expect(ctx.roots.count == 1 && ctx.roots[0].root == Mac.home)
        #expect(ctx.roots[0].newest?.url == files[2].url && ctx.roots[0].previous?.url == files[1].url)
        #expect(ctx.roots[0].excluding == ["/Users/me/dev", "/Users/me/scratch"], "the SSD's volumes inside ~")
        let ssd = model.context(for: Mac.entry("SSD", in: model.entries))
        #expect(ssd.roots.count == 3 && ssd.roots.allSatisfy { $0.newest == nil && $0.excluding.isEmpty })
        #expect(!ssd.hasScan && ctx.hasScan && ctx.comparable.count == 1)
    }

    @Test func theReviewHookOpensTheOldSnapshotsOfTheDisksRoots() async throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.refreshDisks()
        let files = try seedSnapshots(rig.store, root: Mac.home, count: 5)
        let hd = Mac.entry("HD", in: model.entries)
        await model.reviewSnapshots(of: hd)
        #expect(model.tabs.review.isOpen)
        #expect(model.tabs.review.entries.map(\.file.url) == [files[1].url, files[0].url])
    }

    @Test func theScannedTotalIsTheSumOverTheRootsNewestSnapshotsAndIsReadOncePerContext() async throws {
        let q = FakeQueries()
        q.setTotal("a1", 30 * GB)
        q.setTotal("b1", 12 * GB)
        let rig = try ModelRig()
        let tabs = TabsModel(
            queries: { q }, access: SnapshotAccess(store: rig.store), store: rig.store, clock: rig.clock,
            keep: { 3 }, makeRemover: { _ in fatalError("not used") }, rescan: { _, _ in }, snapshotsChanged: {})
        let ctx = context(rootSnaps("/r/a", newest: "a1"), rootSnaps("/r/b", newest: "b1"), rootSnaps("/r/c", newest: nil))
        await tabs.refreshScanned(ctx)
        #expect(tabs.scannedBytes["disk"] == 42 * GB)
        q.setTotal("a1", 1)
        await tabs.refreshScanned(ctx)
        #expect(tabs.scannedBytes["disk"] == 42 * GB, "not asked again for the same snapshots")
        await tabs.refreshScanned(context(rootSnaps("/r/a", newest: nil)))
        #expect(tabs.scannedBytes["disk"] == nil)
    }

    @Test func theGrowthNotificationNamesTheDiskTheGrowthAndTheFolderAndOpensGrowth() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.refreshDisks()
        let ssd = Mac.entry("SSD", in: model.entries)
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        let n = AppModel.growthNotification(entry: ssd, result: GrowthAlertResult(
            diskDelta: Int64(14 * GB), since: since, folder: "/Users/me/dev/foo/target", folderDelta: Int64(8 * GB)))
        #expect(n.title.hasPrefix("SSD: +14 GB since ") && n.body.hasSuffix("/dev/foo/target +8 GB"))
        #expect(n.tab == .growth && n.diskKey == ssd.key && n.id == "growth.\(ssd.key)")
        let none = AppModel.growthNotification(entry: ssd, result: GrowthAlertResult(diskDelta: Int64(11 * GB), since: since, folder: nil, folderDelta: 0))
        #expect(none.body.contains("External"))
    }

    @Test func aPublishedScanThatGrewTheDiskPostsOneGrowthNotificationWhenItsLastRootIsDone() async throws {
        // The previous snapshot (seeded, 2 days old) holds 100 GB; the scan that publishes now holds 114 GB,
        // 14 GB of the growth in ~/big.
        let old = OldSnapshotName()
        let rig = try ModelRig(runner: ScriptedRunner(query: { snapshot, sql in
            let before = snapshot.hasSuffix(old.value)
            if sql.contains("is_directory") {
                guard sql.contains("'/Users/me/'") else { return "[]" }
                return #"[{"path":"/Users/me/big","bytes":"\#(before ? 1_000_000_000 : 15_000_000_000)","files":"5","is_directory":true}]"#
            }
            return #"[{"bytes":"\#(before ? 100_000_000_000 : 114_000_000_000)","files":"10"}]"#
        }))
        rig.catalog.set(Array(Mac.volumes.prefix(2)))
        let model = rig.model()
        model.refreshDisks()
        let seeded = try seedSnapshots(rig.store, root: Mac.home, count: 1, now: rig.clock.now().addingTimeInterval(-2 * 86_400))
        old.value = seeded[0].url.lastPathComponent
        await model.locateDisky()
        model.scanNow(Mac.entry("HD", in: model.entries))
        await model.scans.waitUntilIdle()
        #expect(await eventually { !rig.notifier.posted.isEmpty })
        #expect(rig.notifier.posted.count == 1)
        let n = rig.notifier.posted[0]
        #expect(n.tab == .growth && n.title.hasPrefix("HD: +14 GB since ") && n.body.hasSuffix("/big +14 GB"))
    }
}

final class OldSnapshotName: @unchecked Sendable { nonisolated(unsafe) var value = "" }
