import Foundation
import Testing
@testable import DiskyKit

@MainActor
@Suite struct LevelLimitTests {
    func many(_ prefix: String, _ count: Int) -> [FolderChildRow] {
        (0..<count).map { child("\(prefix)/f\($0)", UInt64(count - $0)) }
    }

    @Test func aLongLevelListsTheFirstRowsAndCountsTheRest() async {
        let q = FakeQueries()
        q.setChildren("a1", "/r/a", many("/r/a", 250))
        let m = FoldersModel(queries: { q }, cache: ChildrenCache())
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        #expect(m.rows.count == FoldersModel.shown && m.hiddenCount == 50 && !m.hiddenIsLowerBound)
        #expect(m.rows[0].path == "/r/a/f0")
    }

    @Test func aLevelCutOffByTheQueryLimitSaysSo() async {
        let q = FakeQueries()
        q.setChildren("a1", "/r/a", many("/r/a", ChildrenCache.fetchLimit))
        let m = FoldersModel(queries: { q }, cache: ChildrenCache())
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        #expect(m.hiddenCount == ChildrenCache.fetchLimit - FoldersModel.shown && m.hiddenIsLowerBound)
    }

    @Test func aShortLevelHidesNothing() async {
        let q = FakeQueries()
        q.setChildren("a1", "/r/a", many("/r/a", 5))
        let m = FoldersModel(queries: { q }, cache: ChildrenCache())
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        #expect(m.hiddenCount == 0)
    }

    @Test func aPathMissingFromATruncatedLevelIsNeitherNewNorGone() {
        let both = [child("/r/a", 100)]
        // The old level was cut off: /r/b may simply be beyond its limit.
        let newer = GrowthDiff.diff(new: both + [child("/r/b", 5)], old: both, days: 1, oldTruncated: true)
        #expect(newer.isEmpty, "not shown as new")
        // The new level was cut off: /r/c may simply be beyond its limit.
        let older = GrowthDiff.diff(new: both, old: both + [child("/r/c", 5)], days: 1, newTruncated: true)
        #expect(older.isEmpty, "not shown as gone")
        // Paths present on both sides are still compared.
        let grown = GrowthDiff.diff(new: [child("/r/a", 150)], old: [child("/r/a", 100)], days: 1, newTruncated: true, oldTruncated: true)
        #expect(grown.map(\.kind) == [.grew])
        // A complete pair still reports new and gone.
        let complete = GrowthDiff.diff(new: both + [child("/r/b", 5)], old: both + [child("/r/c", 5)], days: 1)
        #expect(complete.map(\.kind).sorted { "\($0)" < "\($1)" } == [.gone, .new])
    }

    @Test func theGrowthModelFlagsAnIncompleteComparison() async {
        let q = FakeQueries()
        q.setChildren("a2", "/r/a", [child("/r/a/x", 80), child("/r/a/new", 7)])
        q.setChildren("a1", "/r/a", many("/r/a/old", ChildrenCache.fetchLimit) + [child("/r/a/x", 30)])
        let m = GrowthModel(queries: { q }, cache: ChildrenCache())
        await m.load(context(rootSnaps("/r/a", newest: "a2", previous: "a1")))
        #expect(m.isIncomplete)
        #expect(m.rows.first?.path == "/r/a/x" && m.rows.first?.kind == .grew)
        #expect(!m.rows.contains { $0.path == "/r/a/new" }, "it may sit in the cut-off old level: not shown as new")
        #expect(m.rows.contains { $0.kind == .gone }, "the new level is complete, so what it lacks is really gone")
    }

    @Test func theCacheKeyHasTheForeignMountsAndTheSizeMode() async {
        let q = FakeQueries()
        q.setChildren("a1", "/r/a", [child("/r/a/x", 1)])
        let m = FoldersModel(queries: { q }, cache: ChildrenCache())
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        #expect(q.childCalls.count == 1)
        await m.load(context(rootSnaps("/r/a", newest: "a1", excluding: ["/r/a/vol"])))
        #expect(q.childCalls.count == 2 && q.excludings.last == ["/r/a/vol"], "a volume mounted inside the root changes the answer")
        await m.load(context(rootSnaps("/r/a", newest: "a1", excluding: ["/r/a/vol"])))
        #expect(q.childCalls.count == 2)
        q.setPhysical(false)
        await m.load(context(rootSnaps("/r/a", newest: "a1", excluding: ["/r/a/vol"])))
        #expect(q.childCalls.count == 3, "logical sizes are not physical sizes")
    }

    @Test func anExtensionLowInEveryRootButHighInTheSumIsNotLost() async {
        let q = FakeQueries()
        func rows(_ p: String) -> [ExtensionRow] {
            (1...99).map { ExtensionRow(ext: "\(p)\($0)", files: FlexUInt64(value: 1), bytes: FlexUInt64(value: 100)) }
                + [ExtensionRow(ext: "x", files: FlexUInt64(value: 1), bytes: FlexUInt64(value: 60))]
        }
        q.setExtensions("a1", rows("a"))
        q.setExtensions("b1", rows("b"))
        let m = TypesModel(queries: { q })
        await m.load(context(rootSnaps("/r/a", newest: "a1"), rootSnaps("/r/b", newest: "b1")))
        #expect(m.rows.first?.ext == "x" && m.rows.first?.bytes == 120 && m.rows.count == 12, "x is 100th in each root")
    }
}

@Suite struct ScanRootOverlapTests {
    func urls(_ paths: String...) -> [URL] { paths.map { URL(fileURLWithPath: $0, isDirectory: true) } }

    @Test func onlyTheOutermostRootOfAnOverlapStays() {
        #expect(DiskMatcher.outermost(urls("/Users/me/dev", "/Users/me", "/Volumes/x")).map(\.path) == ["/Users/me", "/Volumes/x"])
        #expect(DiskMatcher.outermost(urls("/a", "/a", "/a/b/c", "/a/b")).map(\.path) == ["/a"])
        #expect(DiskMatcher.outermost(urls("/a/bc", "/a/b")).map(\.path) == ["/a/bc", "/a/b"], "a sibling with the same prefix is not inside")
        #expect(DiskMatcher.outermost(urls("/", "/Volumes/x")).map(\.path) == ["/"])
        #expect(DiskMatcher.outermost([]).isEmpty)
    }

    @Test func aCandidateConflictsWithARootItIsInsideEqualToOrContains() {
        let roots = urls("/Users/me", "/Volumes/x")
        #expect(DiskMatcher.conflict(of: URL(fileURLWithPath: "/Users/me/dev"), with: roots)?.path == "/Users/me")
        #expect(DiskMatcher.conflict(of: URL(fileURLWithPath: "/Users/me"), with: roots)?.path == "/Users/me")
        #expect(DiskMatcher.conflict(of: URL(fileURLWithPath: "/Users"), with: roots)?.path == "/Users/me")
        #expect(DiskMatcher.conflict(of: URL(fileURLWithPath: "/Users/mem"), with: roots) == nil)
        #expect(DiskMatcher.conflict(of: URL(fileURLWithPath: "/Volumes/y"), with: roots) == nil)
    }

    @Test func settingsLoadedWithOverlapsKeepTheOutermostRootsOnly() {
        var setting = DiskSetting(volumeUUIDs: ["A"], shortName: "X", isWatched: true,
                                  scanRoots: ["/Users/me/dev", "/Users/me", "/Volumes/x/a", "/Volumes/x"])
        let disk = DiskGrouping.group([Mac.volume("/Volumes/x", "x", disk: "disk9")])[0]
        #expect(DiskMatcher.scanRoots(for: DiskEntry(setting: setting, disk: disk), home: Mac.home).map(\.path) == ["/Users/me", "/Volumes/x"])
        setting.scanRoots = nil
        let overlapping = DiskGrouping.group([Mac.volume("/Volumes/x", "x", disk: "disk9"), Mac.volume("/Volumes/x/inner", "i", disk: "disk9")])[0]
        #expect(DiskMatcher.scanRoots(for: DiskEntry(setting: setting, disk: overlapping), home: Mac.home).map(\.path) == ["/Volumes/x"])
    }

    @MainActor @Test func theModelRefusesAnOverlappingRootOfTheSameDiskButNotOfAnotherDisk() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.refreshDisks()
        let hd = Mac.entry("HD", in: model.entries), ssd = Mac.entry("SSD", in: model.entries)
        let refused = model.addScanRoots([URL(fileURLWithPath: "/Users/me/Documents"), URL(fileURLWithPath: "/Users")], to: hd.key)
        #expect(refused.map(\.root.path) == ["/Users/me/Documents", "/Users"])
        #expect(refused.allSatisfy { $0.conflict.path == "/Users/me" })
        #expect(model.scanRoots(for: Mac.entry("HD", in: model.entries)).map(\.path) == ["/Users/me"], "nothing changed")
        #expect(model.entries.first { $0.key == hd.key }?.setting.scanRoots == nil)
        // The SSD's own roots may nest in the HD's (the foreign-mount rule handles that).
        #expect(model.addScanRoots([URL(fileURLWithPath: "/Users/me/dev/sub")], to: ssd.key).count == 1, "inside ~/dev of the same disk")
        #expect(model.addScanRoots([URL(fileURLWithPath: "/Volumes/other")], to: ssd.key).isEmpty)
        #expect(model.scanRoots(for: Mac.entry("SSD", in: model.entries)).map(\.path).contains("/Volumes/other"))
        #expect(model.addScanRoots([URL(fileURLWithPath: "/Users/me/Library")], to: ssd.key).isEmpty, "inside the HD's root, but another disk")
    }
}

@MainActor
@Suite struct CleanupSelectionResetTests {
    func ready(_ rig: CleanupRig, newest: String = "s1") async throws -> String {
        let a = try rig.make("a/node_modules")
        rig.queries.setCleanup(newest, [hit(a, "node_modules", 100)])
        await rig.model.load(rig.context(newest: newest), categories: ["node_modules"])
        rig.model.toggle(rig.model.groups[0].items[0])
        return a
    }

    @Test func aNewScanClearsTheSelectionAndSaysSo() async throws {
        let rig = try CleanupRig()
        let a = try await ready(rig)
        #expect(rig.model.selected == [a])
        rig.queries.setCleanup("s2", [hit(a, "node_modules", 100)])
        await rig.model.load(rig.context(newest: "s2"), categories: ["node_modules"])
        #expect(rig.model.selected.isEmpty && rig.model.selectionOutdated, "nothing is pre-checked from an older dry run")
        rig.model.toggle(rig.model.groups[0].items[0])
        #expect(!rig.model.selectionOutdated)
    }

    @Test func anOpenConfirmationForAnOutdatedSelectionIsClosed() async throws {
        let rig = try CleanupRig()
        let a = try await ready(rig)
        rig.model.beginConfirm()
        #expect(rig.model.sheet == .confirm)
        rig.model.noteContext(rig.context(newest: "s2"), categories: ["node_modules"])
        #expect(rig.model.sheet == .none && rig.model.selected.isEmpty && rig.model.selectionOutdated)
        #expect(FileManager.default.fileExists(atPath: a))
        await rig.model.confirm()
        #expect(rig.model.sheet == .none && rig.model.outcomes.isEmpty, "nothing to confirm any more")
    }

    @Test func switchingDiskOrCategoriesClearsTheSelectionButAReloadOfTheSameStateKeepsIt() async throws {
        let rig = try CleanupRig()
        let a = try await ready(rig)
        await rig.model.load(rig.context(), categories: ["node_modules"])
        #expect(rig.model.selected == [a], "same scans, same categories")
        await rig.model.load(rig.context(), categories: ["node_modules", "target"])
        #expect(rig.model.selected.isEmpty, "other categories")
        rig.model.toggle(rig.model.groups[0].items[0])
        var other = rig.context()
        other = DiskContext(diskKey: "other", diskName: "O", roots: other.roots)
        await rig.model.load(other, categories: ["node_modules", "target"])
        #expect(rig.model.selected.isEmpty)
    }

    @Test func aResultsSheetIsNotClosedByARescan() async throws {
        let rig = try CleanupRig()
        _ = try await ready(rig)
        rig.model.beginConfirm()
        await rig.model.confirm()
        #expect(rig.model.sheet == .results)
        rig.model.noteContext(rig.context(newest: "s2"), categories: ["node_modules"])
        #expect(rig.model.sheet == .results)
    }
}

@MainActor
@Suite struct CleanupWithoutADiskTests {
    @Test func unmountingTheLastWatchedDiskClosesTheConfirmationAndClearsTheSelection() async throws {
        let item = Mac.home.appending(path: "app/node_modules").path
        let rig = try ModelRig(runner: ScriptedRunner(cleanup: { _ in
            #"{"applied":false,"kind":"cleanup","records":[{"path":"\#(item)","category":"node_modules","bytes":100,"files":3}],"summary":[],"total_bytes":100,"schema_version":1}"#
        }))
        let hdOnly = Array(Mac.volumes.prefix(2))
        rig.catalog.set(hdOnly)
        let model = rig.model()
        model.refreshDisks()
        _ = try seedSnapshots(rig.store, root: Mac.home, count: 1)
        await model.locateDisky()
        let hd = Mac.entry("HD", in: model.entries)
        let cleanup = model.tabs.cleanup
        await cleanup.load(model.context(for: hd), categories: model.cleanupCategories)
        cleanup.toggle(cleanup.groups[0].items[0])
        cleanup.beginConfirm()
        #expect(cleanup.sheet == .confirm && cleanup.selected == [item])

        rig.catalog.set([])
        model.refreshDisks()
        #expect(model.selectedEntry == nil, "the only watched disk is gone and not shown")
        model.cleanupContextChanged()
        #expect(cleanup.sheet == .none && cleanup.selected.isEmpty && cleanup.selectionOutdated)
        await cleanup.confirm()
        #expect(cleanup.outcomes.isEmpty, "nothing can be confirmed from the old selection")

        rig.catalog.set(hdOnly)
        model.refreshDisks()
        model.cleanupContextChanged()
        await cleanup.load(model.context(for: Mac.entry("HD", in: model.entries)), categories: model.cleanupCategories)
        #expect(cleanup.groups.count == 1 && cleanup.selected.isEmpty && cleanup.sheet == .none, "back: an unchecked list")
    }

    @Test func aResultsSheetSurvivesTheDiskDisappearing() async throws {
        let rig = try CleanupRig()
        _ = try await CleanupSelectionResetTests().ready(rig)
        rig.model.beginConfirm()
        await rig.model.confirm()
        rig.model.noDiskSelected()
        #expect(rig.model.sheet == .results)
    }
}

@MainActor
@Suite struct SizeModeTests {
    @Test func theExactTopTwelveEvenWhenAnExtensionRanksLowInEveryRoot() async {
        let q = FakeQueries()
        func rows(_ p: String) -> [ExtensionRow] {
            (1...250).map { ExtensionRow(ext: "\(p)\($0)", files: FlexUInt64(value: 1), bytes: FlexUInt64(value: 100)) }
                + [ExtensionRow(ext: "x", files: FlexUInt64(value: 1), bytes: FlexUInt64(value: 60))]
        }
        q.setExtensions("a1", rows("a"))
        q.setExtensions("b1", rows("b"))
        let m = TypesModel(queries: { q })
        await m.load(context(rootSnaps("/r/a", newest: "a1"), rootSnaps("/r/b", newest: "b1")))
        #expect(m.rows.first?.ext == "x" && m.rows.first?.bytes == 120, "251st in each root, first in the sum")
    }

    @Test func switchingSizeOnDiskReloadsEveryQueryBackedResult() async throws {
        let log = Journal()
        let rig = try ModelRig(runner: ScriptedRunner(query: { _, sql in
            log.add(sql.contains("physical_size") ? "physical" : "logical")
            return "[]"
        }))
        rig.catalog.set(Array(Mac.volumes.prefix(2)))
        let model = rig.model()
        model.refreshDisks()
        _ = try seedSnapshots(rig.store, root: Mac.home, count: 2)
        await model.locateDisky()
        let hd = Mac.entry("HD", in: model.entries)
        func loadAll(_ context: DiskContext) async {
            await model.tabs.folders.load(context)
            await model.tabs.files.load(context)
            await model.tabs.types.load(context)
            await model.tabs.growth.load(context)
            await model.tabs.refreshScanned(context)
        }
        let before = model.context(for: hd)
        await loadAll(before)
        let first = log.lines
        #expect(first.count == 5 && Set(first) == ["physical"], "folders, files, types, growth (the newest level is shared with Folders), scanned")

        model.updateSettings { $0.physical = false }
        let after = model.context(for: Mac.entry("HD", in: model.entries))
        #expect(after != before && !after.physical, "what the views key their loads on changes")
        await loadAll(after)
        let second = Array(log.lines.dropFirst(first.count))
        #expect(second.count == first.count && Set(second) == ["logical"], "every result was asked again, in the new mode")
    }
}
