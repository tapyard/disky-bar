import Darwin
import Foundation
import Testing
@testable import DiskyKit

/// R5b on real folders under `tmp/test-run/` (an external volume on the owner's Mac). Each test
/// removes what it moved into a Trash folder; nothing outside the test folders is touched.
@Suite(.serialized) struct RemoverTests {
    static let targets = [CleanupTarget(name: "node_modules", basenames: ["node_modules"])]
    static let check = RemovalCheck(targets: targets)

    /// A fixed trash folder (a fake `VolumeTrash`).
    struct FixedTrash: VolumeTrash {
        let url: URL
        func trashDirectory(for item: URL) throws -> URL { url }
    }

    static func inode(_ path: String) -> (dev: dev_t, ino: ino_t)? {
        var info = stat()
        return lstat(path, &info) == 0 ? (info.st_dev, info.st_ino) : nil
    }

    static func exists(_ path: String) -> Bool { inode(path) != nil }

    /// `<base>/root/proj/node_modules/pkg/index.js` and `<base>/outside/node_modules/keep.txt`.
    static func makeTree(in base: URL) throws -> (root: URL, item: String, outside: String) {
        let fm = FileManager.default
        let root = base.appending(path: "root")
        try fm.createDirectory(at: root.appending(path: "proj/node_modules/pkg"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appending(path: "proj/node_modules/pkg/index.js"))
        let outside = base.appending(path: "outside/node_modules")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outside.appending(path: "keep.txt"))
        return (root, root.path + "/proj/node_modules", outside.path)
    }

    static func candidate(_ path: String, root: URL) -> RemovalCandidate {
        RemovalCandidate(path: path, category: "node_modules", bytes: 1, scanRoot: root, snapshotDate: Date())
    }

    static func remover(_ trash: any VolumeTrash, hook: (@Sendable (RemovalCandidate) -> Void)? = nil) -> Remover {
        Remover(check: check, trash: trash, clock: { Date() }, beforeMove: hook)
    }

    static func trashURL(_ outcome: RemovalOutcome) -> URL? {
        switch outcome {
        case .trashed(_, let url), .changedDuringMove(_, let url): url
        default: nil
        }
    }

    /// Runs `body` and afterwards removes everything the test moved into a Trash folder.
    static func cleaningTrash(_ body: (inout [URL]) async throws -> Void) async throws {
        var moved: [URL] = []
        defer { for url in moved { try? FileManager.default.removeItem(at: url) } }
        try await body(&moved)
    }

    @Test func movesIntoTheTrashOfItsOwnVolumeKeepingTheInode() async throws {
        try await TestDirectory.with { dir in
            try await Self.cleaningTrash { moved in
                let (root, item, _) = try Self.makeTree(in: dir)
                let before = try #require(Self.inode(item))
                let systemTrash = try SystemVolumeTrash().trashDirectory(for: URL(fileURLWithPath: item))
                let outcomes = await Self.remover(SystemVolumeTrash()).remove([Self.candidate(item, root: root)])
                moved += outcomes.compactMap(Self.trashURL)

                guard case .trashed(let original, let url) = try #require(outcomes.first) else {
                    Issue.record("not trashed: \(outcomes)"); return
                }
                #expect(original == item && !Self.exists(item))
                #expect(url.deletingLastPathComponent().standardizedFileURL.path == systemTrash.standardizedFileURL.path)
                #expect(url.lastPathComponent.hasPrefix("node_modules 20"))
                let after = try #require(Self.inode(url.path))
                #expect(after.dev == before.dev && after.ino == before.ino)
                #expect(Self.exists(url.path + "/pkg/index.js"))
                // Not the startup volume here: the volume's own `.Trashes/<uid>`, not `~/.Trash`.
                if before.dev != Self.inode(NSHomeDirectory())?.dev {
                    #expect(systemTrash.path.hasSuffix("/.Trashes/\(getuid())"))
                }
            }
        }
    }

    @Test func sameNameInTheSameSecondGetsASuffixAndRejectsStayPut() async throws {
        try await TestDirectory.with { dir in
            let (root, item, _) = try Self.makeTree(in: dir)
            let second = root.path + "/other/node_modules", src = root.path + "/proj/src"
            try FileManager.default.createDirectory(atPath: second, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: src, withIntermediateDirectories: true)
            let trash = dir.appending(path: "trash")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let fixed = Date() + 1   // after the candidates' snapshot date
            let remover = Remover(check: Self.check, trash: FixedTrash(url: trash), clock: { fixed }, beforeMove: nil)
            let outcomes = await remover.remove([Self.candidate(item, root: root), Self.candidate(src, root: root),
                                                 Self.candidate(second, root: root)])
            #expect(outcomes[1] == .rejected(src, .basenameMismatch) && Self.exists(src))
            let names = outcomes.compactMap(Self.trashURL).map(\.lastPathComponent)
            #expect(names.count == 2 && names[1] == names[0] + " 2", "\(outcomes)")
            let inTrash = try FileManager.default.contentsOfDirectory(atPath: trash.path)
            #expect(inTrash.sorted() == names.sorted())
        }
    }

    /// Between the check and the rename the item is replaced by a symlink to a folder outside the
    /// root: the symlink itself is moved, never the outside folder.
    @Test func anItemSwappedForASymlinkNeverMovesTheTarget() async throws {
        try await TestDirectory.with { dir in
            let (root, item, outside) = try Self.makeTree(in: dir)
            let trash = dir.appending(path: "trash")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let hook: @Sendable (RemovalCandidate) -> Void = { c in
                #expect(rename(c.path, root.path + "/proj/aside") == 0)
                #expect(symlink(outside, c.path) == 0)
            }
            let outcomes = await Self.remover(FixedTrash(url: trash), hook: hook).remove([Self.candidate(item, root: root)])
            guard case .changedDuringMove(item, let url) = try #require(outcomes.first) else {
                Issue.record("expected changedDuringMove: \(outcomes)"); return
            }
            var info = stat()
            #expect(lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK)
            #expect(Self.exists(outside + "/keep.txt"))
            #expect(Self.exists(root.path + "/proj/aside/pkg/index.js"))
        }
    }

    /// Between the check and the rename an ancestor is renamed and replaced by a symlink to a
    /// folder with an item of the same name: the pinned original moves, the outside one stays.
    @Test func anAncestorSwappedForASymlinkNeverRedirectsTheMove() async throws {
        try await TestDirectory.with { dir in
            let (root, item, outside) = try Self.makeTree(in: dir)
            let before = try #require(Self.inode(item))
            let trash = dir.appending(path: "trash")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let hook: @Sendable (RemovalCandidate) -> Void = { _ in
                #expect(rename(root.path + "/proj", root.path + "/proj-moved") == 0)
                #expect(symlink(URL(fileURLWithPath: outside).deletingLastPathComponent().path, root.path + "/proj") == 0)
            }
            let outcomes = await Self.remover(FixedTrash(url: trash), hook: hook).remove([Self.candidate(item, root: root)])
            guard case .trashed(item, let url) = try #require(outcomes.first) else {
                Issue.record("expected trashed: \(outcomes)"); return
            }
            let after = try #require(Self.inode(url.path))
            #expect(after.ino == before.ino)
            #expect(Self.exists(outside + "/keep.txt"))
            #expect(!Self.exists(root.path + "/proj-moved/node_modules"))
        }
    }

    @Test func aSymlinkOnTheWayFailsTheMove() async throws {
        try await TestDirectory.with { dir in
            let (root, _, _) = try Self.makeTree(in: dir)
            try FileManager.default.createSymbolicLink(atPath: root.path + "/inner", withDestinationPath: root.path + "/proj")
            let trash = dir.appending(path: "trash")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let outcomes = await Self.remover(FixedTrash(url: trash)).remove([Self.candidate(root.path + "/inner/node_modules", root: root)])
            guard case .failed = try #require(outcomes.first) else { Issue.record("\(outcomes)"); return }
            #expect(Self.exists(root.path + "/proj/node_modules/pkg/index.js"))
            let inTrash = try FileManager.default.contentsOfDirectory(atPath: trash.path)
            #expect(inTrash.isEmpty)
        }
    }

    /// `a/\u{301}b`: a `/` followed by a combining mark is still a separator; the walk must not hand
    /// `a/\u{301}b` to one `openat` (that would follow the symlink `a`).
    @Test func aSymlinkBeforeACombiningMarkFailsTheMove() async throws {
        try await TestDirectory.with { dir in
            let (root, _, _) = try Self.makeTree(in: dir)
            let real = root.path + "/real/\u{301}b/node_modules"
            try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: root.path + "/a", withDestinationPath: root.path + "/real")
            let trash = dir.appending(path: "trash")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            let outcomes = await Self.remover(FixedTrash(url: trash)).remove([Self.candidate(root.path + "/a/\u{301}b/node_modules", root: root)])
            guard case .failed = try #require(outcomes.first) else { Issue.record("\(outcomes)"); return }
            #expect(Self.exists(real))
        }
    }

    @Test func aTrashOnAnotherDeviceOrASymlinkedTrashFailsAndMovesNothing() async throws {
        try await TestDirectory.with { dir in
            let (root, item, _) = try Self.makeTree(in: dir)
            // `/` is the sealed system volume: another device than any test folder.
            try #require(Self.inode("/")?.dev != Self.inode(item)?.dev)
            let other = await Self.remover(FixedTrash(url: URL(fileURLWithPath: "/"))).remove([Self.candidate(item, root: root)])
            guard case .failed(item, let reason) = try #require(other.first) else { Issue.record("\(other)"); return }
            #expect(reason.contains("another volume"))
            #expect(Self.exists(item + "/pkg/index.js"))

            let real = dir.appending(path: "trash"), link = dir.appending(path: "trash-link")
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let linked = await Self.remover(FixedTrash(url: link)).remove([Self.candidate(item, root: root)])
            guard case .failed = try #require(linked.first) else { Issue.record("\(linked)"); return }
            #expect(Self.exists(item + "/pkg/index.js"))
            let inTrash = try FileManager.default.contentsOfDirectory(atPath: real.path)
            #expect(inTrash.isEmpty)
        }
    }

    /// Opt-in (`DISKYBAR_TEST_STARTUP_VOLUME=1`): the same move on the startup volume, into `~/.Trash`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DISKYBAR_TEST_STARTUP_VOLUME"] == "1",
                   "set DISKYBAR_TEST_STARTUP_VOLUME=1 to move a test folder into ~/.Trash"))
    func movesIntoTheStartupVolumesTrash() async throws {
        let base = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                               appropriateFor: URL(fileURLWithPath: NSHomeDirectory()), create: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try await Self.cleaningTrash { moved in
            let (root, item, _) = try Self.makeTree(in: base)
            let before = try #require(Self.inode(item))
            let outcomes = await Self.remover(SystemVolumeTrash()).remove([Self.candidate(item, root: root)])
            moved += outcomes.compactMap(Self.trashURL)
            guard case .trashed(_, let url) = try #require(outcomes.first) else { Issue.record("\(outcomes)"); return }
            #expect(url.deletingLastPathComponent().resolvingSymlinksInPath().path
                    == URL(fileURLWithPath: NSHomeDirectory() + "/.Trash").resolvingSymlinksInPath().path)
            #expect(Self.inode(url.path)?.ino == before.ino)
        }
    }
}
