import Foundation
import Testing
@testable import DiskyKit

@MainActor
@Suite struct FoldersModelTests {
    let queries = FakeQueries()
    func model(_ q: FakeQueries? = nil) -> FoldersModel {
        let q = q ?? queries
        return FoldersModel(queries: { q }, cache: ChildrenCache())
    }

    @Test func theTopLevelMergesTheChildrenOfAllRootsLargestFirst() async {
        queries.setChildren("a1", "/r/a", [child("/r/a/big", 50), child("/r/a/small", 5), child("/r/a/file", 8, dir: false)])
        queries.setChildren("b1", "/r/b", [child("/r/b/mid", 20)])
        let m = model()
        await m.load(context(rootSnaps("/r/a", newest: "a1"), rootSnaps("/r/b", newest: "b1"), rootSnaps("/r/c", newest: nil)))
        #expect(m.rows.map(\.path) == ["/r/a/big", "/r/b/mid", "/r/a/file", "/r/a/small"])
        #expect(m.rows.map(\.share) == [1, 0.4, 0.16, 0.1])
        #expect(m.stack.isEmpty && m.error == nil && !m.isLoading)
    }

    @Test func drillingDownAsksTheSnapshotOfTheRootThatHoldsTheFolderAndTheBreadcrumbGoesBack() async {
        queries.setChildren("a1", "/r/a", [child("/r/a/x", 50), child("/r/a/f", 1, dir: false)])
        queries.setChildren("b1", "/r/b", [child("/r/b/y", 20)])
        queries.setChildren("b1", "/r/b/y", [child("/r/b/y/z", 15)])
        queries.setChildren("b1", "/r/b/y/z", [child("/r/b/y/z/deep", 9, dir: false)])
        let m = model()
        await m.load(context(rootSnaps("/r/a", newest: "a1"), rootSnaps("/r/b", newest: "b1")))
        await m.open(m.rows.first { $0.path == "/r/a/f" }!)
        #expect(m.stack.isEmpty, "a file is not opened")
        await m.open(m.rows.first { $0.path == "/r/b/y" }!)
        #expect(m.stack == ["/r/b/y"] && m.rows.map(\.path) == ["/r/b/y/z"])
        await m.open(m.rows[0])
        #expect(m.stack == ["/r/b/y", "/r/b/y/z"] && m.rows.map(\.path) == ["/r/b/y/z/deep"])
        #expect(queries.childCalls.suffix(2) == ["b1|/r/b/y", "b1|/r/b/y/z"])
        await m.up(to: 1)
        #expect(m.stack == ["/r/b/y"] && m.rows.map(\.path) == ["/r/b/y/z"])
        await m.up(to: 0)
        #expect(m.stack.isEmpty && m.rows.count == 3)
    }

    @Test func eachLevelIsQueriedOncePerSnapshotAndANewSnapshotAsksAgain() async {
        queries.setChildren("a1", "/r/a", [child("/r/a/x", 50)])
        queries.setChildren("a1", "/r/a/x", [child("/r/a/x/y", 5)])
        let m = model()
        let first = context(rootSnaps("/r/a", newest: "a1"))
        await m.load(first)
        await m.open(m.rows[0])
        await m.up(to: 0)
        await m.open(m.rows[0])
        await m.load(first)
        #expect(queries.childCalls == ["a1|/r/a", "a1|/r/a/x"], "top level and /r/a/x each asked once")
        queries.setChildren("a2", "/r/a/x", [child("/r/a/x/y", 7)])
        await m.load(context(rootSnaps("/r/a", newest: "a2")))
        #expect(m.stack == ["/r/a/x"] && m.rows.first?.bytes == 7, "the drill-down stays on the same disk; a2 is read")
    }

    @Test func foreignMountPointsAreExcludedFromEveryQuery() async {
        queries.setChildren("a1", "/r/a", [child("/r/a/x", 1)])
        let m = model()
        await m.load(context(rootSnaps("/r/a", newest: "a1", excluding: ["/r/a/dev"])))
        #expect(queries.excludings == [["/r/a/dev"]])
    }

    @Test func aDiskWithoutScansShowsNothingAndAFailureShowsItsText() async {
        let m = model()
        await m.load(context(rootSnaps("/r/a", newest: nil)))
        #expect(m.rows.isEmpty && m.error == nil)
        queries.fail(with: DiskyError(kind: .io, title: "disk error", detail: "unreadable"))
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        #expect(m.rows.isEmpty && m.error == "disk error: unreadable")
    }

    @Test func aLoadCancelledByItsViewGoingAwayIsNotAnError() async {
        queries.fail(with: .cancelled)
        let m = model()
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        #expect(m.error == nil && !m.isLoading)
    }

    @Test func anotherDiskStartsAtTheTopLevel() async {
        queries.setChildren("a1", "/r/a", [child("/r/a/x", 1)])
        let m = model()
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        await m.open(m.rows[0])
        await m.load(DiskContext(diskKey: "other", diskName: "O", roots: [rootSnaps("/r/a", newest: "a1")]))
        #expect(m.stack.isEmpty)
    }
}

@MainActor
@Suite struct GrowthTests {
    @Test func theDiffClassifiesEachFolderAndSortsByDelta() {
        let old = [child("/r/grew", 100), child("/r/shrank", 300), child("/r/same", 50), child("/r/gone", 40)]
        let new = [child("/r/grew", 160), child("/r/shrank", 200), child("/r/same", 50), child("/r/new", 25, dir: false)]
        let rows = GrowthDiff.diff(new: new, old: old, days: 2)
        #expect(rows.map(\.path) == ["/r/grew", "/r/new", "/r/gone", "/r/shrank"])
        #expect(rows.map(\.kind) == [.grew, .new, .gone, .shrank])
        #expect(rows.map(\.delta) == [60, 25, -40, -100])
        #expect(rows[0].ratePerDay == 30 && rows[3].ratePerDay == -50 && !rows[1].isDirectory)
        #expect(rows[2].newBytes == 0 && rows[2].oldBytes == 40)
    }

    @Test func noRateForSnapshotsLessThanAnHourApart() {
        let rows = GrowthDiff.diff(new: [child("/r/a", 10)], old: [child("/r/a", 5)], days: 0.01)
        #expect(rows[0].ratePerDay == nil)
        #expect(GrowthDiff.diff(new: [child("/r/a", 10)], old: [child("/r/a", 5)], days: nil)[0].ratePerDay == nil)
    }

    func model(_ q: FakeQueries) -> GrowthModel { GrowthModel(queries: { q }, cache: ChildrenCache()) }

    @Test func oneSnapshotIsTheEmptyState() async {
        let m = model(FakeQueries())
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        #expect(m.needsTwoScans && m.rows.isEmpty)
    }

    @Test func rootsWithTwoSnapshotsAreComparedAndTheOthersSkipped() async {
        let q = FakeQueries()
        q.setChildren("a2", "/r/a", [child("/r/a/x", 80), child("/r/a/y", 10)])
        q.setChildren("a1", "/r/a", [child("/r/a/x", 30), child("/r/a/y", 10)])
        q.setChildren("b2", "/r/b", [child("/r/b/z", 5)])
        let m = model(q)
        await m.load(context(rootSnaps("/r/a", newest: "a2", previous: "a1", daysApart: 5), rootSnaps("/r/b", newest: "b2")))
        #expect(!m.needsTwoScans)
        #expect(m.rows.map(\.path) == ["/r/a/x"] && m.rows[0].delta == 50 && m.rows[0].ratePerDay == 10)
        #expect(q.childCalls.allSatisfy { !$0.hasPrefix("b2") })
    }

    @Test func drillingDownDiffsTheFolderOnBothSnapshots() async {
        let q = FakeQueries()
        q.setChildren("a2", "/r/a", [child("/r/a/x", 80)])
        q.setChildren("a1", "/r/a", [child("/r/a/x", 30)])
        q.setChildren("a2", "/r/a/x", [child("/r/a/x/t", 70), child("/r/a/x/n", 10)])
        q.setChildren("a1", "/r/a/x", [child("/r/a/x/t", 30)])
        let m = model(q)
        await m.load(context(rootSnaps("/r/a", newest: "a2", previous: "a1")))
        await m.open(m.rows[0])
        #expect(m.stack == ["/r/a/x"] && m.rows.map(\.path) == ["/r/a/x/t", "/r/a/x/n"] && m.rows.map(\.kind) == [.grew, .new])
        await m.up(to: 0)
        #expect(m.rows.map(\.path) == ["/r/a/x"])
    }
}

@MainActor
@Suite struct FilesAndTypesTests {
    @Test func filesAreMergedAcrossRootsAndCappedAtFifteen() async {
        let q = FakeQueries()
        q.setTopFiles("a1", (1...15).map { TopFileRow(path: "/r/a/f\($0)", size: FlexUInt64(value: UInt64($0) * 10), mtime: FlexUInt64(value: 1_700_000_000)) })
        q.setTopFiles("b1", [TopFileRow(path: "/r/b/huge", size: FlexUInt64(value: 1000), mtime: nil)])
        let m = FilesModel(queries: { q })
        await m.load(context(rootSnaps("/r/a", newest: "a1"), rootSnaps("/r/b", newest: "b1")))
        #expect(m.rows.count == 15 && m.rows[0].path == "/r/b/huge" && m.rows[1].path == "/r/a/f15")
        #expect(m.rows[0].modified == nil && m.rows[1].modified == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(m.rows[1].name == "f15" && m.rows[1].parent == "/r/a")
        #expect(!m.rows.contains { $0.path == "/r/a/f1" }, "the smallest fell off")
    }

    @Test func typesAreSummedAcrossRootsAndNoExtensionIsKept() async {
        let q = FakeQueries()
        func row(_ e: String, _ files: UInt64, _ bytes: UInt64) -> ExtensionRow { ExtensionRow(ext: e, files: FlexUInt64(value: files), bytes: FlexUInt64(value: bytes)) }
        q.setExtensions("a1", [row("mov", 2, 500), row("", 10, 90), row("txt", 5, 10)])
        q.setExtensions("b1", [row("txt", 7, 700), row("mov", 1, 100)])
        let m = TypesModel(queries: { q })
        await m.load(context(rootSnaps("/r/a", newest: "a1"), rootSnaps("/r/b", newest: "b1")))
        #expect(m.rows.map(\.ext) == ["txt", "mov", DiskQuery.noExtension])
        #expect(m.rows[0].bytes == 710 && m.rows[0].files == 12 && m.rows[1].bytes == 600 && m.rows[1].files == 3)
        #expect(m.rows.last?.hasExtension == false && m.rows[0].hasExtension)
        #expect(m.rows[0].share == 1 && m.rows[1].share == 600.0 / 710.0)
    }

    @Test func typesAreCappedAtTwelve() async {
        let q = FakeQueries()
        q.setExtensions("a1", (1...20).map { ExtensionRow(ext: "e\($0)", files: FlexUInt64(value: 1), bytes: FlexUInt64(value: UInt64($0))) })
        let m = TypesModel(queries: { q })
        await m.load(context(rootSnaps("/r/a", newest: "a1")))
        #expect(m.rows.count == 12 && m.rows[0].ext == "e20")
    }
}
