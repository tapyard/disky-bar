import Foundation
import os
import Testing
@testable import DiskyKit

@Suite struct DiskyClientTests {
    let snapshot = URL(fileURLWithPath: "/data/snap.db")

    @Test func queriesPassFormatPhysicalSnapshotAndLimit() async throws {
        let runner = FakeRunner(stdout: try DiskyFixture.data("dirs.json"))
        let dirs = try await DiskyClient.fake(runner).dirs(snapshot, limit: 5)
        #expect(dirs.count == 4)
        #expect(runner.calls == [.init(binary: "/usr/local/bin/disky",
            args: ["dirs", "--format", "json", "--physical", "--snapshot", "/data/snap.db", "--limit", "5"])])
    }

    @Test func noPhysicalFlagWhenSizeOnDiskIsOff() async throws {
        let runner = FakeRunner(stdout: try DiskyFixture.data("top.json"))
        _ = try await DiskyClient.fake(runner, physical: false).top(snapshot, limit: 15)
        #expect(runner.calls[0].args == ["top", "--format", "json", "--snapshot", "/data/snap.db", "--limit", "15"])
    }

    @Test func statsAndExt() async throws {
        let stats = try await DiskyClient.fake(FakeRunner(stdout: try DiskyFixture.data("stats.json"))).stats(snapshot)
        #expect(stats.files == 6)
        let ext = try await DiskyClient.fake(FakeRunner(stdout: try DiskyFixture.data("ext.json"))).ext(snapshot, limit: 12)
        #expect(ext.count == 5)
    }

    @Test func cleanupIsADryRunWithAnExplicitLimit() async throws {
        let runner = FakeRunner(stdout: try DiskyFixture.data("cleanup.json"))
        let report = try await DiskyClient.fake(runner).cleanup(snapshot, targets: ["node_modules", "target"], limit: 5000)
        #expect(report.records.count == 2)
        let args = runner.calls[0].args
        #expect(args == ["cleanup", "--format", "json", "--snapshot", "/data/snap.db",
                         "--target", "node_modules,target", "--limit", "5000"])
        #expect(!args.contains("--apply") && !args.contains("--reversible"))
    }

    @Test func cleanupWithoutCategoriesRunsNothing() async throws {
        // disky would fall back to ALL default categories, dist and build included.
        let runner = FakeRunner(stdout: Data())
        let report = try await DiskyClient.fake(runner).cleanup(snapshot, targets: [], limit: 5000)
        #expect(report == CleanupReport())
        #expect(runner.calls.isEmpty)
    }

    @Test func aCleanupAnswerThatClaimsToBeAppliedIsRejected() async throws {
        let json = #"{"applied":true,"kind":"cleanup","records":[],"removed":[],"schema_version":1,"summary":[],"total_bytes":0}"#
        let runner = FakeRunner(stdout: Data(json.utf8))
        await #expect(throws: DiskyError.self) {
            try await DiskyClient.fake(runner).cleanup(snapshot, targets: ["target"], limit: 10)
        }
    }

    @Test func cleanupTargetsComeFromTheSchema() async throws {
        let runner = FakeRunner(stdout: try DiskyFixture.data("schema.json"))
        let targets = try await DiskyClient.fake(runner).cleanupTargets()
        #expect(runner.calls[0].args == ["schema", "--format", "json"])
        #expect(targets.map(\.name) == ["node_modules", "target", "pycache", "next", "dist", "build", "venv", "gradle", "pytest"])
        #expect(targets.first { $0.name == "venv" }?.basenames == [".venv", "venv"])
    }

    @Test func queryDecodesRowsAndPassesTheStatementLast() async throws {
        struct Row: Decodable, Sendable, Equatable { let bytes: FlexUInt64; let files: FlexUInt64 }
        let runner = FakeRunner(stdout: try DiskyFixture.data("query_sum.json"))
        let sql = SafeSQL(text: "SELECT COALESCE(SUM(size), 0) AS bytes, COUNT(*) AS files FROM files")
        let rows = try await DiskyClient.fake(runner).query(snapshot, sql, limit: 10, as: Row.self)
        #expect(rows.map(\.bytes.value) == [557_003])
        #expect(runner.calls[0].args == ["query", "--format", "json", "--snapshot", "/data/snap.db", "--limit", "10", sql.text])
    }

    @Test(arguments: ["DELETE FROM files", "  drop table files", "UPDATE files SET size = 0", "WITH x AS (SELECT 1) DELETE FROM files", "SELECTED",
                      "SELECT 1; DELETE FROM files", "SELECT 1;", "SELECT ';'",
                      "SELECT 1;\u{301} DELETE FROM files", "SELECT 1\u{37E} DELETE FROM files".replacingOccurrences(of: "\u{37E}", with: ";\u{20D2}"),
                      "SELECT\u{301} 1", "SELECT_x", "SELECT1", "SELECTé"])
    func queryRefusesAnythingButSelect(text: String) async {
        struct Row: Decodable, Sendable { let x: Int }
        let runner = FakeRunner(stdout: Data())
        let error = await #expect(throws: DiskyError.self) {
            try await DiskyClient.fake(runner).query(URL(fileURLWithPath: "/s.db"), SafeSQL(text: text), limit: 1, as: Row.self)
        }
        #expect(error?.kind == .usage)
        #expect(runner.calls.isEmpty)
    }

    @Test(arguments: ["SELECT 1", "select 1", "\n\t SELECT\n1", "SELECT(1)", "SELECT 'é' AS \"x\u{301}\""])
    func queryAcceptsASingleSelect(text: String) async throws {
        struct Row: Decodable, Sendable { let x: FlexUInt64 }
        let runner = FakeRunner(stdout: Data(#"{"kind":"query","schema_version":1,"records":[]}"#.utf8))
        _ = try await DiskyClient.fake(runner).query(snapshot, SafeSQL(text: text), limit: 1, as: Row.self)
        #expect(runner.calls.count == 1)
    }

    @Test func scanRefusesAnExistingDatabaseAndDanglingSymlinkWithoutRunningDisky() async throws {
        try await TestDirectory.with { dir in
            let existing = dir.appending(path: "final.db"), dangling = dir.appending(path: "dangling.db")
            try Data([1]).write(to: existing)
            try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: dir.appending(path: "nowhere.db"))
            let runner = FakeRunner(stderrLines: try DiskyFixture.text("scan.stderr.ndjson").split(separator: "\n").map(String.init))
            for db in [existing, dangling] {
                let error = await #expect(throws: DiskyError.self) {
                    try await DiskyClient.fake(runner).scan(root: dir, db: db) { _ in }
                }
                #expect(error?.kind == .usage)
            }
            #expect(runner.calls.isEmpty)
            #expect(try Data(contentsOf: existing) == Data([1]))
        }
    }

    @Test func scanReportsProgressAndReturnsTheDoneCounts() async throws {
        let runner = FakeRunner(stdout: Data(), stderrLines: try DiskyFixture.text("scan.stderr.ndjson").split(separator: "\n").map(String.init))
        let seen = OSAllocatedUnfairLock<[ScanProgress]>(initialState: [])
        let db = URL(fileURLWithPath: "/store/.x.partial.db")  // does not exist
        let result = try await DiskyClient.fake(runner).scan(root: URL(fileURLWithPath: "/Users/me"), db: db) { p in
            seen.withLock { $0.append(p) }
        }
        #expect(result == ScanResult(db: db, scanned: 15, bytes: 557_003))
        #expect(seen.withLock { $0 } == [ScanProgress(scanned: 15, bytes: 557_003)])
        #expect(runner.calls[0].args == ["scan", "--format", "json", "--db", "/store/.x.partial.db", "/Users/me"])
    }

    @Test(arguments: [
        #"{"event":"done","scanned":5,"schema_version":1}"#,                       // no bytes
        #"{"event":"done","bytes":5,"schema_version":1}"#,                         // no scanned
        #"{"event":"done","scanned":5,"bytes":5}"#,                                // no schema_version
        #"{"event":"done","scanned":5,"bytes":5,"schema_version":2}"#,             // future schema
    ])
    func aMalformedDoneEventDoesNotCountAsDone(line: String) async {
        let runner = FakeRunner(stderrLines: [line])
        let error = await #expect(throws: DiskyError.self) {
            try await DiskyClient.fake(runner).scan(root: URL(fileURLWithPath: "/r"), db: URL(fileURLWithPath: "/nope/d.db")) { _ in }
        }
        guard case .decode? = error?.kind else { Issue.record("expected .decode, got \(String(describing: error))"); return }
    }

    @Test func aScanWithoutADoneEventIsADecodeError() async {
        let runner = FakeRunner(stderrLines: [#"{"event":"start","schema_version":1}"#])
        let error = await #expect(throws: DiskyError.self) {
            try await DiskyClient.fake(runner).scan(root: URL(fileURLWithPath: "/r"), db: URL(fileURLWithPath: "/d.db")) { _ in }
        }
        guard case .decode? = error?.kind else { Issue.record("expected .decode, got \(String(describing: error))"); return }
    }

    @Test func exitFiveWithoutCancellationIsAPartialScan() async throws {
        let runner = FakeRunner(stderr: try DiskyFixture.text("scan_cancelled.stderr.ndjson"), exit: 5)
        let error = await #expect(throws: DiskyError.self) {
            try await DiskyClient.fake(runner).scan(root: URL(fileURLWithPath: "/r"), db: URL(fileURLWithPath: "/d.db")) { _ in }
        }
        #expect(error?.kind == .partialScan)
    }

    @Test func cancellingTheTaskSignalsAndThrowsCancelled() async throws {
        let stderr = try DiskyFixture.text("scan_cancelled.stderr.ndjson")
        let signalled = OSAllocatedUnfairLock(initialState: false)
        let runner = FakeRunner { _, _, cancel in
            // The real disky exits 5 after SIGINT; wait for the signal like it does.
            await withCheckedContinuation { c in cancel!.onCancel { signalled.withLock { $0 = true }; c.resume() } }
            return ProcessResult(stdout: Data(), stderr: stderr, exitCode: 5)
        }
        let client = DiskyClient.fake(runner)
        let task = Task { try await client.scan(root: URL(fileURLWithPath: "/r"), db: URL(fileURLWithPath: "/d.db")) { _ in } }
        while runner.calls.isEmpty { await Task.yield() }
        task.cancel()
        let error = await #expect(throws: DiskyError.self) { try await task.value }
        #expect(error?.kind == .cancelled)
        #expect(signalled.withLock { $0 })
    }

    @Test func aFailingExitBecomesAMappedError() async throws {
        let runner = FakeRunner(stderr: try DiskyFixture.text("error_io.stderr.json"), exit: 3)
        let error = await #expect(throws: DiskyError.self) { try await DiskyClient.fake(runner).stats(snapshot) }
        #expect(error?.kind == .io)
        #expect(error?.title == "i/o error")
    }
}
