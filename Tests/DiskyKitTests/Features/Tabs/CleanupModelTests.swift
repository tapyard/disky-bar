import Foundation
import Testing
@testable import DiskyKit

/// The Trash of the test: a folder beside the tree, on the same volume.
struct FolderTrash: VolumeTrash {
    let url: URL
    func trashDirectory(for item: URL) throws -> URL { url }
}

func hit(_ path: String, _ category: String, _ bytes: UInt64) -> CleanupHit {
    CleanupHit(path: path, category: category, bytes: bytes, files: 3)
}

let cleanupTargets = [
    CleanupTarget(name: "node_modules", basenames: ["node_modules"]),
    CleanupTarget(name: "target", basenames: ["target"]),
    CleanupTarget(name: "pycache", basenames: ["__pycache__"]),
]

@MainActor
final class CleanupRig {
    let dir: TestDirectory
    let queries = FakeQueries()
    let clock = FixedClock()
    var rescans: [(String, [URL])] = []
    let root: URL
    let trash: URL
    var model: CleanupModel!

    init() throws {
        dir = try TestDirectory()
        root = dir.url.appending(path: "root", directoryHint: .isDirectory)
        trash = dir.url.appending(path: "trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        queries.setTargets(cleanupTargets)
        let trashURL = trash, clock = clock
        model = CleanupModel(
            queries: { [queries] in queries },
            makeRemover: { targets in
                Remover(check: RemovalCheck(targets: targets, maxSnapshotAge: CleanupModel.maxSnapshotAge),
                        trash: FolderTrash(url: trashURL), clock: { clock.now() })
            },
            clock: clock, rescan: { [unowned self] key, roots in self.rescans.append((key, roots)) })
    }

    deinit { dir.remove() }

    /// A folder with a file in it, e.g. `root/app/node_modules`.
    @discardableResult func make(_ relative: String) throws -> String {
        let url = root.appending(path: relative, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url.appending(path: "file"))
        return url.path
    }

    func context(snapshotAge: TimeInterval = 3600, excluding: [String] = [], newest: String = "s1") -> DiskContext {
        let snapshot = SnapshotFile(url: URL(fileURLWithPath: "/snapshots/\(newest).db"), date: clock.now().addingTimeInterval(-snapshotAge), bytes: 1)
        return DiskContext(diskKey: "disk", diskName: "Disk",
                           roots: [RootSnapshots(root: root, newest: snapshot, previous: nil, excluding: excluding)])
    }
}

@MainActor
@Suite struct CleanupModelTests {
    @Test func hitsAreGroupedByCategoryInSettingsOrderWithTotalsAndNothingIsChecked() async throws {
        let rig = try CleanupRig()
        let a = try rig.make("a/node_modules"), b = try rig.make("b/node_modules"), t = try rig.make("a/target")
        rig.queries.setCleanup("s1", [hit(t, "target", 5), hit(a, "node_modules", 100), hit(b, "node_modules", 300)])
        await rig.model.load(rig.context(), categories: ["node_modules", "target"])
        #expect(rig.model.groups.map(\.category) == ["node_modules", "target"])
        #expect(rig.model.groups[0].items.map(\.path) == [b, a], "largest first")
        #expect(rig.model.groups[0].totalBytes == 400)
        #expect(rig.model.selected.isEmpty && rig.model.selectedBytes == 0 && rig.model.cappedRoots.isEmpty)
    }

    @Test func hitsUnderForeignMountPointsAreDropped() async throws {
        let rig = try CleanupRig()
        let mount = rig.root.appending(path: "dev").path
        rig.queries.setCleanup("s1", [hit(mount + "/p/node_modules", "node_modules", 9), hit(mount, "node_modules", 1),
                                      hit(rig.root.path + "/devious/node_modules", "node_modules", 2)])
        await rig.model.load(rig.context(excluding: [mount]), categories: ["node_modules"])
        #expect(rig.model.groups.flatMap(\.items).map(\.bytes) == [2], "/devious is not under /dev")
    }

    @Test func aRootThatReturnsTheLimitIsMarkedCapped() async throws {
        let rig = try CleanupRig()
        rig.queries.setCleanup("s1", (0..<CleanupModel.hitLimit).map { hit("/r/p\($0)/node_modules", "node_modules", UInt64($0)) })
        await rig.model.load(rig.context(), categories: ["node_modules"])
        #expect(rig.model.cappedRoots == [rig.root])
        #expect(rig.model.groups[0].items.count == CleanupModel.hitLimit)
    }

    @Test func selectionByItemAndByGroup() async throws {
        let rig = try CleanupRig()
        rig.queries.setCleanup("s1", [hit("/r/a/node_modules", "node_modules", 10), hit("/r/b/node_modules", "node_modules", 20), hit("/r/a/target", "target", 5)])
        await rig.model.load(rig.context(), categories: ["node_modules", "target"])
        let nm = rig.model.groups[0]
        rig.model.toggle(nm.items[0])
        #expect(rig.model.selectedBytes == 20 && !rig.model.isGroupSelected(nm))
        rig.model.toggleGroup(nm)
        #expect(rig.model.isGroupSelected(nm) && rig.model.selectedBytes == 30)
        rig.model.toggleGroup(nm)
        #expect(rig.model.selected.isEmpty)
    }

    @Test func nothingOpensTheSheetWithoutASelection() async throws {
        let rig = try CleanupRig()
        rig.queries.setCleanup("s1", [hit("/r/a/node_modules", "node_modules", 10)])
        await rig.model.load(rig.context(), categories: ["node_modules"])
        rig.model.beginConfirm()
        #expect(rig.model.sheet == .none)
    }

    @Test func confirmingMovesTheCheckedFoldersToTheTrashAndReportsEach() async throws {
        let rig = try CleanupRig()
        let a = try rig.make("a/node_modules"), b = try rig.make("b/node_modules"), keep = try rig.make("c/node_modules")
        let missing = rig.root.appending(path: "d/target").path
        rig.queries.setCleanup("s1", [hit(a, "node_modules", 100), hit(b, "node_modules", 50), hit(keep, "node_modules", 7), hit(missing, "target", 20)])
        await rig.model.load(rig.context(), categories: ["node_modules", "target"])
        for item in rig.model.groups.flatMap(\.items) where item.path != keep { rig.model.toggle(item) }
        rig.model.beginConfirm()
        #expect(rig.model.sheet == .confirm && !rig.model.isStale && rig.model.selectedItems.count == 3)
        await rig.model.confirm()
        #expect(rig.model.sheet == .results)
        let status = Dictionary(uniqueKeysWithValues: rig.model.outcomes.map { ($0.path, $0.status) })
        #expect(status[a] == .moved && status[b] == .moved && status[missing] == .notMoved(.missing))
        #expect(rig.model.freedBytes == 150, "only what really moved")
        #expect(!FileManager.default.fileExists(atPath: a) && !FileManager.default.fileExists(atPath: b))
        #expect(FileManager.default.fileExists(atPath: keep), "what was not checked stays")
        #expect((try FileManager.default.contentsOfDirectory(atPath: rig.trash.path)).count == 2)
        #expect(rig.model.groups.flatMap(\.items).map(\.path).sorted() == [keep, missing].sorted(), "moved rows leave the list")
        #expect(rig.model.selected.isEmpty)
        rig.model.rescanAfterMove()
        #expect(rig.rescans.count == 1 && rig.rescans[0].1 == [rig.root] && rig.model.sheet == .none)
    }

    @Test func aStaleSnapshotOffersARescanAndMovesNothing() async throws {
        let rig = try CleanupRig()
        let a = try rig.make("a/node_modules")
        rig.queries.setCleanup("s1", [hit(a, "node_modules", 100)])
        await rig.model.load(rig.context(snapshotAge: 25 * 3600), categories: ["node_modules"])
        rig.model.toggle(rig.model.groups[0].items[0])
        rig.model.beginConfirm()
        #expect(rig.model.isStale && rig.model.staleRoots == [rig.root])
        await rig.model.confirm()
        #expect(rig.model.sheet == .confirm && FileManager.default.fileExists(atPath: a), "no move from an old list")
        rig.model.rescanStale()
        #expect(rig.rescans.map(\.1) == [[rig.root]] && rig.rescans[0].0 == "disk")
        #expect(rig.model.sheet == .none && rig.model.selected.isEmpty)
    }

    @Test func theSnapshotGrowingStaleWhileTheSheetIsOpenStopsTheMove() async throws {
        let rig = try CleanupRig()
        let a = try rig.make("a/node_modules")
        rig.queries.setCleanup("s1", [hit(a, "node_modules", 100)])
        await rig.model.load(rig.context(snapshotAge: 23.9 * 3600), categories: ["node_modules"])
        rig.model.toggle(rig.model.groups[0].items[0])
        rig.model.beginConfirm()
        #expect(!rig.model.isStale)
        rig.clock.advance(3600)
        await rig.model.confirm()
        #expect(FileManager.default.fileExists(atPath: a) && rig.model.sheet == .confirm)
    }

    @Test func cancellingTheSheetKeepsTheSelectionAndMovesNothing() async throws {
        let rig = try CleanupRig()
        let a = try rig.make("a/node_modules")
        rig.queries.setCleanup("s1", [hit(a, "node_modules", 100)])
        await rig.model.load(rig.context(), categories: ["node_modules"])
        rig.model.toggle(rig.model.groups[0].items[0])
        rig.model.beginConfirm()
        rig.model.cancelSheet()
        #expect(rig.model.sheet == .none && rig.model.selected == [a] && FileManager.default.fileExists(atPath: a))
    }

    @Test func aLoadFailureIsShown() async throws {
        let rig = try CleanupRig()
        rig.queries.fail(with: DiskyError(kind: .generic, title: "boom"))
        await rig.model.load(rig.context(), categories: ["node_modules"])
        #expect(rig.model.error == "boom" && rig.model.groups.isEmpty)
    }
}
