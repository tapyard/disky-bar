import Foundation
import Testing
@testable import DiskyKit

@Suite struct GrowthAlertTests {
    /// Two snapshots of one root: before (`a1`) and after (`a2`).
    func fixture(_ q: FakeQueries, before: UInt64, after: UInt64, root: String = "/r/a", prefix: String = "a") -> RootSnapshots {
        q.setTotal("\(prefix)1", before)
        q.setTotal("\(prefix)2", after)
        return rootSnaps(root, newest: "\(prefix)2", previous: "\(prefix)1")
    }

    @Test func belowTheThresholdThereIsNoAlert() async throws {
        let q = FakeQueries()
        let ctx = context(fixture(q, before: 100 * GB, after: 108 * GB))
        #expect(try await GrowthAlert.evaluate(ctx, queries: q, threshold: 10 * GB) == nil)
        #expect(try await GrowthAlert.evaluate(context(fixture(q, before: 100 * GB, after: 110 * GB)), queries: q, threshold: 10 * GB) == nil, "exactly the threshold is not more")
        #expect(try await GrowthAlert.evaluate(context(fixture(q, before: 100 * GB, after: 90 * GB)), queries: q, threshold: 10 * GB) == nil)
    }

    @Test func aRootWithoutAPairIsLeftOut() async throws {
        let q = FakeQueries()
        q.setTotal("a2", 500 * GB)
        let ctx = context(rootSnaps("/r/a", newest: "a2"))
        #expect(try await GrowthAlert.evaluate(ctx, queries: q, threshold: 10 * GB) == nil)
    }

    @Test func theTotalsOfAllRootsAreSummedAndTheLargestGrowerIsTraced() async throws {
        let q = FakeQueries()
        let ctx = context(fixture(q, before: 100 * GB, after: 106 * GB, root: "/r/a", prefix: "a"),
                          fixture(q, before: 50 * GB, after: 60 * GB, root: "/r/b", prefix: "b"))
        q.setChildren("b2", "/r/b", [child("/r/b/x", 40 * GB)])
        q.setChildren("b1", "/r/b", [child("/r/b/x", 30 * GB)])
        q.setChildren("b2", "/r/b/x", [child("/r/b/x/target", 9 * GB, dir: true)])
        q.setChildren("b1", "/r/b/x", [])
        let result = try #require(try await GrowthAlert.evaluate(ctx, queries: q, threshold: 10 * GB))
        #expect(result.diskDelta == Int64(16 * GB))
        #expect(result.folder == "/r/b/x/target" && result.folderDelta == Int64(9 * GB))
        #expect(result.since == ctx.roots[1].previous?.date)
    }

    @Test func noGrowingChildAtTheFirstLevelNamesNoFolder() async throws {
        let q = FakeQueries()
        let ctx = context(fixture(q, before: 0, after: 20 * GB))
        q.setChildren("a2", "/r/a", [child("/r/a/x", 5 * GB)])
        q.setChildren("a1", "/r/a", [child("/r/a/x", 9 * GB)])
        let result = try #require(try await GrowthAlert.evaluate(ctx, queries: q, threshold: 10 * GB))
        #expect(result.folder == nil && result.diskDelta == Int64(20 * GB))
    }

    func descend(_ tree: [String: [GrowthRow]]) async throws -> (path: String, delta: Int64)? {
        try await GrowthAlert.topGrower(root: "/r") { tree[$0] ?? [] }
    }

    func grow(_ path: String, _ delta: UInt64, dir: Bool = true) -> GrowthRow {
        GrowthRow(path: path, kind: .grew, newBytes: delta, oldBytes: 0, isDirectory: dir, ratePerDay: nil)
    }

    @Test func itStopsWhenTheLargestChildHoldsLessThanHalfOfItsParent() async throws {
        let tree = ["/r": [grow("/r/a", 10), grow("/r/b", 3)],
                    "/r/a": [grow("/r/a/x", 5), grow("/r/a/y", 4)],
                    "/r/a/x": [grow("/r/a/x/z", 2)]]
        let top = try await descend(tree)
        #expect(top?.path == "/r/a/x" && top?.delta == 5, "5 is half of 10: on; 2 is less than half of 5: stop")
    }

    @Test func itStopsAtTheFirstLevelWhenTheChildrenAreSmall() async throws {
        let tree = ["/r": [grow("/r/a", 10)], "/r/a": [grow("/r/a/x", 4)]]
        #expect(try await descend(tree)?.path == "/r/a")
    }

    @Test func itGoesDownAtMostFourLevels() async throws {
        let tree = ["/r": [grow("/r/1", 10)], "/r/1": [grow("/r/1/2", 10)], "/r/1/2": [grow("/r/1/2/3", 10)],
                    "/r/1/2/3": [grow("/r/1/2/3/4", 10)], "/r/1/2/3/4": [grow("/r/1/2/3/4/5", 10)]]
        #expect(try await descend(tree)?.path == "/r/1/2/3/4")
    }

    @Test func itNeverDescendsIntoAFileAndIgnoresShrinkage() async throws {
        let tree = ["/r": [grow("/r/big.bin", 10, dir: false),
                           GrowthRow(path: "/r/shrunk", kind: .shrank, newBytes: 0, oldBytes: 50, isDirectory: true, ratePerDay: nil)],
                    "/r/big.bin": [grow("/r/big.bin/x", 10)]]
        #expect(try await descend(tree)?.path == "/r/big.bin")
        #expect(try await descend(["/r": [GrowthRow(path: "/r/s", kind: .shrank, newBytes: 0, oldBytes: 5, isDirectory: true, ratePerDay: nil)]]) == nil)
    }
}
