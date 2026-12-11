import Foundation
import Testing
@testable import DiskyKit

/// The installed disky, in a scratch HOME (it never touches the real data folder).
/// Skipped, with the reason, when disky 0.11+ is not installed.
@Suite struct DiskyIntegrationTests {
    static let realHome = NSHomeDirectory()
    /// The first installed candidate of the locator's fixed list (found synchronously, for `.enabled`).
    static let installedPath = [realHome + "/.cargo/bin/disky", "/opt/homebrew/bin/disky", "/usr/local/bin/disky"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    static var diskyInstalled: Bool { installedPath != nil }
    static var installed: DiskyBinary? { installedPath.map { DiskyBinary(url: URL(fileURLWithPath: $0), version: "") } }
    static let skipNote: Comment = "disky 0.11+ is not installed (cargo install disky): integration tests skipped"

    /// Runs `body` with a client whose disky sees a scratch HOME, and a tree with cleanup candidates.
    func withScratch(_ body: (DiskyClient, SnapshotStore, URL, URL) async throws -> Void) async throws {
        try await TestDirectory.with { dir in
            let home = dir.appending(path: "home"), tree = dir.appending(path: "tree")
            for sub in ["proj/node_modules/pkg", "proj/src", "rust/target/debug", "docs"] {
                try FileManager.default.createDirectory(at: tree.appending(path: sub), withIntermediateDirectories: true)
            }
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            for (path, size) in [("proj/node_modules/pkg/big.bin", 300_000), ("rust/target/debug/lib.rlib", 120_000),
                                 ("proj/src/main.rs", 50_000), ("docs/it's (odd) 100%_name.txt", 7_000)] {
                try Data(repeating: 0x61, count: size).write(to: tree.appending(path: path))
            }
            let client = DiskyClient(binary: Self.installed!, runner: SystemProcessRunner(environment: ["HOME": home.path]), physical: false)
            try await body(client, SnapshotStore(base: dir.appending(path: "snapshots")), tree, home)
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func theLocatorFindsTheInstalledDisky() async throws {
        let binary = try await DiskyLocator.locate(saved: nil, environment: ["HOME": Self.realHome], runner: SystemProcessRunner()).get()
        #expect(binary.url.path == Self.installedPath)
        #expect(binary.version.hasPrefix("0.") || binary.version.hasPrefix("1."))
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func scanPublishThenQueryEverything() async throws {
        try await withScratch { client, store, tree, home in
            let partial = try store.partialSnapshotURL(root: tree)
            let result = try await client.scan(root: tree, db: partial) { _ in }
            #expect(result.scanned > 0 && result.bytes == 477_000)
            let snapshot = try store.publish(partial: partial, root: tree, scannedAt: Date())
            #expect(try store.snapshots(root: tree).map(\.url) == [snapshot.url])
            let diskyOwnFolder = home.appending(path: "Library/Application Support/disky").path
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: diskyOwnFolder)) ?? []).isEmpty,
                    "an explicit --db must not write into disky's own data folder")

            let stats = try await client.stats(snapshot.url)
            #expect(stats.totalBytes == 477_000 && stats.files == 4 && !stats.partial)
            #expect(stats.scanRoot == tree.path && stats.scannedAt != nil)

            let dirs = try await client.dirs(snapshot.url, limit: 2)
            #expect(dirs.count == 2 && dirs[0].totalSize == 300_000)
            let top = try await client.top(snapshot.url, limit: 3)
            #expect(top.map(\.size) == [300_000, 120_000, 50_000])
            let ext = try await client.ext(snapshot.url, limit: 10)
            #expect(Set(ext.map(\.ext)) == ["bin", "rlib", "rs", "txt"])

            let targets = try await client.cleanupTargets()
            #expect(targets.contains(CleanupTarget(name: "target", basenames: ["target"])))
            let report = try await client.cleanup(snapshot.url, targets: ["node_modules", "target"], limit: 5000)
            #expect(!report.applied && report.totalBytes == 420_000)
            #expect(report.records.map(\.category).sorted() == ["node_modules", "target"])
            #expect(FileManager.default.fileExists(atPath: tree.appending(path: "proj/node_modules").path), "a dry run removes nothing")

            struct Row: Decodable, Sendable { let bytes: FlexUInt64; let files: FlexUInt64 }
            let sql = SafeSQL(text: "SELECT COALESCE(SUM(size), 0) AS bytes, COUNT(*) AS files FROM files WHERE is_dir = false")
            let rows = try await client.query(snapshot.url, sql, limit: 10, as: Row.self)
            #expect(rows.map(\.bytes.value) == [477_000] && rows.map(\.files.value) == [4])
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func aMissingSnapshotIsAMappedError() async throws {
        try await withScratch { client, _, tree, _ in
            let error = await #expect(throws: DiskyError.self) { try await client.stats(tree.appending(path: "missing.db")) }
            #expect(error?.exitCode != nil && error?.exitCode != 0)
            #expect(error?.title.isEmpty == false)
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func cancellingAScanYieldsCancelledAndTheStoreDropsThePartial() async throws {
        let big = URL(fileURLWithPath: "/Applications")
        try await withScratch { client, store, _, _ in
            let partial = try store.partialSnapshotURL(root: big)
            let task = Task { try await client.scan(root: big, db: partial) { _ in } }
            try await Task.sleep(for: .milliseconds(400))
            task.cancel()
            do {
                _ = try await task.value
                try Test.cancel("/Applications scanned in under 0.4 s: too small to cancel on this Mac (scan cancel is not exercised)")
            } catch let error as DiskyError {
                #expect(error.kind == .cancelled)
                try store.discardPartial(partial)
                #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory(for: big).path).isEmpty)
                #expect(try store.snapshots(root: big).isEmpty)
            }
        }
    }
}
