import Darwin
import Foundation
import Testing
@testable import DiskyKit

/// R5a: every rule with a passing and a failing case, on a real tree under `tmp/test-run/`.
@Suite struct RemovalCheckTests {
    static let targets = [CleanupTarget(name: "node_modules", basenames: ["node_modules"]),
                          CleanupTarget(name: "target", basenames: ["target"])]
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// `dir/root/proj/node_modules` (the good case) and `dir/outside/node_modules` (never inside).
    func withTree(_ body: (URL, URL) throws -> Void) throws {
        try TestDirectory.with { dir in
            let fm = FileManager.default
            let root = dir.appending(path: "root"), outside = dir.appending(path: "outside")
            for sub in ["proj/node_modules/pkg", "proj/src", "x/Library/Caches/node_modules",
                        ".cargo/registry/src/target", "rust/target"] {
                try fm.createDirectory(at: root.appending(path: sub), withIntermediateDirectories: true)
            }
            try fm.createDirectory(at: outside.appending(path: "node_modules"), withIntermediateDirectories: true)
            try body(dir, root)
        }
    }

    func candidate(_ path: String, root: URL, category: String = "node_modules", age: TimeInterval = 60) -> RemovalCandidate {
        RemovalCandidate(path: path, category: category, bytes: 1, scanRoot: root, snapshotDate: Self.now - age)
    }

    func verify(_ c: RemovalCandidate, home: String = NSHomeDirectory()) -> RemovalRejection? {
        RemovalCheck(targets: Self.targets, maxSnapshotAge: 86_400, home: home).verify(c, now: Self.now)
    }

    @Test func aCleanupFolderInsideTheRootPasses() throws {
        try withTree { _, root in
            #expect(verify(candidate(root.path + "/proj/node_modules", root: root)) == nil)
            #expect(verify(candidate(root.path + "/rust/target", root: root, category: "target")) == nil)
        }
    }

    @Test func rule1_strictlyInsideTheRootAndStandardized() throws {
        try withTree { dir, root in
            let p = root.path
            #expect(verify(candidate(dir.path + "/outside/node_modules", root: root)) == .notInsideRoot)
            #expect(verify(candidate(p, root: root)) == .notInsideRoot)
            #expect(verify(candidate(p + "/proj/../proj/node_modules", root: root)) == .notInsideRoot)
            #expect(verify(candidate(p + "/proj/./node_modules", root: root)) == .notInsideRoot)
            #expect(verify(candidate(p + "//proj/node_modules", root: root)) == .notInsideRoot)
            #expect(verify(candidate(p + "/proj/node_modules/", root: root)) == .notInsideRoot)
            #expect(verify(candidate("proj/node_modules", root: root)) == .notInsideRoot)
            #expect(verify(candidate(p + "/../outside/node_modules", root: root)) == .notInsideRoot)
            // A folder on the way is a symlink that leads outside: resolved, the parent is outside.
            try FileManager.default.createSymbolicLink(atPath: p + "/link", withDestinationPath: dir.path + "/outside")
            #expect(verify(candidate(p + "/link/node_modules", root: root)) == .notInsideRoot)
            // ... and one that stays inside passes R5a (the move itself refuses any symlink on the way).
            try FileManager.default.createSymbolicLink(atPath: p + "/inner", withDestinationPath: p + "/proj")
            #expect(verify(candidate(p + "/inner/node_modules", root: root)) == nil)
        }
    }

    @Test func rule2_anExistingDirectoryNotASymlink() throws {
        try withTree { dir, root in
            let p = root.path, fm = FileManager.default
            #expect(verify(candidate(p + "/proj/gone/node_modules", root: root)) == .missing)
            #expect(verify(candidate(p + "/gone/node_modules", root: root)) == .missing)
            try fm.createDirectory(atPath: p + "/file", withIntermediateDirectories: true)
            try Data("x".utf8).write(to: URL(fileURLWithPath: p + "/file/node_modules"))
            #expect(verify(candidate(p + "/file/node_modules", root: root)) == .notDirectory)
            try fm.createDirectory(atPath: p + "/linked", withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: p + "/linked/node_modules", withDestinationPath: dir.path + "/outside/node_modules")
            #expect(verify(candidate(p + "/linked/node_modules", root: root)) == .symlink)
            // The scan root itself is a symlink (to the real root): refused.
            let rootLink = dir.appending(path: "rootlink")
            try fm.createSymbolicLink(atPath: rootLink.path, withDestinationPath: p)
            #expect(verify(candidate(rootLink.path + "/proj/node_modules", root: rootLink)) == .symlink)
        }
    }

    @Test func rule3_theBasenameOfItsCategory() throws {
        try withTree { _, root in
            #expect(verify(candidate(root.path + "/proj/src", root: root)) == .basenameMismatch)
            #expect(verify(candidate(root.path + "/rust/target", root: root, category: "node_modules")) == .basenameMismatch)
            #expect(verify(candidate(root.path + "/proj/node_modules", root: root, category: "venv")) == .unknownCategory)
        }
    }

    @Test func rule4_protectedPaths() throws {
        try withTree { _, root in
            #expect(verify(candidate(root.path + "/x/Library/Caches/node_modules", root: root)) == .protectedPath)
            // A combining mark after the `/` does not hide the protected substring.
            try FileManager.default.createDirectory(atPath: root.path + "/x/Library/Caches/\u{301}y/node_modules", withIntermediateDirectories: true)
            #expect(verify(candidate(root.path + "/x/Library/Caches/\u{301}y/node_modules", root: root)) == .protectedPath)
            #expect(verify(candidate(root.path + "/.cargo/registry/src/target", root: root, category: "target")) == .protectedPath)
            // The home folder itself (here a test home whose basename is a target name).
            #expect(verify(candidate(root.path + "/rust/target", root: root, category: "target"),
                           home: root.path + "/rust/target") == .protectedPath)
            #expect(verify(candidate(root.path + "/rust/target", root: root, category: "target"),
                           home: root.path + "/rust") == nil)
        }
    }

    /// The real system folders as candidates (read-only checks; nothing is moved). Their basenames
    /// are made a category so the check reaches rule 4.
    @Test func rule4_exactSystemPathsAndHomeAreProtected() throws {
        let home = NSHomeDirectory()
        let homeName = URL(fileURLWithPath: home).lastPathComponent
        let check = RemovalCheck(targets: [CleanupTarget(name: "test", basenames: ["System", "Library", "Applications", "Users", homeName])],
                                 maxSnapshotAge: 86_400, home: home)
        func verify(_ path: String, root: String) -> RemovalRejection? {
            check.verify(RemovalCandidate(path: path, category: "test", bytes: 1, scanRoot: URL(fileURLWithPath: root),
                                          snapshotDate: Self.now - 60), now: Self.now)
        }
        for path in ["/System", "/Library", "/Applications", "/Users"] {
            #expect(verify(path, root: "/") == .protectedPath, "\(path)")
        }
        #expect(verify(home, root: URL(fileURLWithPath: home).deletingLastPathComponent().path) == .protectedPath)
        #expect(verify(home, root: "/") == .protectedPath)
        #expect(verify("/", root: "/") == .notInsideRoot)
    }

    /// `/System/Volumes/Data` is the data volume mounted inside the sealed system volume; both
    /// report the same `st_dev`, so only the mount table shows it is a volume root.
    @Test(.enabled(if: RemovalCheckTests.isMountPoint("/System/Volumes/Data"), "/System/Volumes/Data is not a mount point here"))
    func rule4_theDataVolumeRootIsProtected() {
        let check = RemovalCheck(targets: [CleanupTarget(name: "test", basenames: ["Data"])], maxSnapshotAge: 86_400, home: NSHomeDirectory())
        let c = RemovalCandidate(path: "/System/Volumes/Data", category: "test", bytes: 1,
                                 scanRoot: URL(fileURLWithPath: "/System/Volumes"), snapshotDate: Self.now - 60)
        #expect(check.verify(c, now: Self.now) == .protectedPath)
    }

    /// The volume this repository is on, when it is not the startup volume (the owner's SSD).
    @Test(.enabled(if: RemovalCheckTests.testVolume != nil, "the repository is on the startup volume: no second mount point to check"))
    func rule4_theTestVolumeRootIsProtected() throws {
        let mount = try #require(Self.testVolume)
        let check = RemovalCheck(targets: [CleanupTarget(name: "test", basenames: [URL(fileURLWithPath: mount).lastPathComponent])],
                                 maxSnapshotAge: 86_400, home: NSHomeDirectory())
        let c = RemovalCandidate(path: mount, category: "test", bytes: 1,
                                 scanRoot: URL(fileURLWithPath: mount).deletingLastPathComponent(), snapshotDate: Self.now - 60)
        #expect(check.verify(c, now: Self.now) == .protectedPath)
    }

    /// By the mount table, not `st_dev` (volumes of one APFS group share it).
    static func isMountPoint(_ path: String) -> Bool { RemovalCheck.mountPoint(of: path) == path }

    /// Mount point of the repository's volume, nil when that is `/`.
    static var testVolume: String? {
        let volume = try? TestDirectory.repositoryRoot.resourceValues(forKeys: [.volumeURLKey]).volume
        guard let path = volume?.path, path != "/", isMountPoint(path) else { return nil }
        return path
    }

    @Test func rule5_theSnapshotIsAtMost24HoursOld() throws {
        try withTree { _, root in
            let path = root.path + "/proj/node_modules"
            #expect(verify(candidate(path, root: root, age: 86_400)) == nil)
            #expect(verify(candidate(path, root: root, age: 86_401)) == .snapshotTooOld)
            #expect(verify(candidate(path, root: root, age: -60)) == .snapshotTooOld)
        }
    }
}
