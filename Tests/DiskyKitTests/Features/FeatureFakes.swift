import Foundation
import os
@testable import DiskyKit

final class FakeCatalog: DiskCatalog, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<[VolumeInfo]>
    init(_ volumes: [VolumeInfo]) { state = .init(initialState: volumes) }
    func disks() -> [DiskInfo] { DiskGrouping.group(state.withLock { $0 }) }
    func set(_ volumes: [VolumeInfo]) { state.withLock { $0 = volumes } }
    func update(_ change: @Sendable (inout [VolumeInfo]) -> Void) { state.withLock { change(&$0) } }
}

/// This Mac (plan fact 14): the internal startup container, the SSD container with three
/// volumes, an HFS stick.
enum Mac {
    static let gb: UInt64 = 1_000_000_000

    static func volume(_ path: String, _ name: String, disk: String, format: String = "apfs", total: UInt64 = 1000 * gb,
                       available: UInt64 = 400 * gb, uuid: String?? = nil, internal isInternal: Bool = false,
                       browsable: Bool = true, startup: Bool = false) -> VolumeInfo {
        VolumeInfo(mountPoint: URL(fileURLWithPath: path), name: name, uuid: uuid ?? "UUID-\(name)", wholeDisk: disk,
                   total: total, available: available, isInternal: isInternal, isBrowsable: browsable,
                   isStartup: startup, format: format)
    }

    static let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)

    static var volumes: [VolumeInfo] {
        [
            volume("/", "Macintosh HD", disk: "disk3", total: 1000 * gb, available: 545 * gb, internal: true, startup: true),
            volume("/System/Volumes/Data", "Macintosh HD - Data", disk: "disk3", total: 1000 * gb, available: 545 * gb,
                   internal: true, browsable: false, startup: true),
            volume("/Users/me/dev", "dev", disk: "disk7", total: 2000 * gb, available: 800 * gb, browsable: false),
            volume("/Volumes/External", "External", disk: "disk7", total: 2000 * gb, available: 800 * gb),
            volume("/Users/me/scratch", "scratch", disk: "disk7", total: 2000 * gb, available: 800 * gb,
                   browsable: false),
            volume("/Volumes/Backup", "Backup", disk: "disk8", format: "hfs", total: 500 * gb, available: 35 * gb),
        ]
    }

    static func entry(_ shortName: String, in entries: [DiskEntry]) -> DiskEntry {
        entries.first { $0.setting.shortName == shortName }!
    }
}

final class FixedClock: WallClock, @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<Date>
    init(_ date: Date = Date(timeIntervalSince1970: 1_800_000_000)) { state = .init(initialState: date) }
    func now() -> Date { state.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { state.withLock { $0 += seconds } }
}

final class FakePower: PowerSource, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: true)
    var isOnACPower: Bool { state.withLock { $0 } }
    func set(_ onAC: Bool) { state.withLock { $0 = onAC } }
}

@MainActor
final class RecordingNotifier: Notifying {
    private(set) var posted: [AppNotification] = []
    func post(_ notification: AppNotification) { posted.append(notification) }
}

final class FakeLoginItem: LoginItemControlling, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (status: LoginItemStatus.notFound, calls: [String]()))
    var calls: [String] { state.withLock { $0.calls } }
    func set(_ status: LoginItemStatus) { state.withLock { $0.status = status } }
    func status() -> LoginItemStatus { state.withLock { $0.calls.append("status"); return $0.status } }
    struct Refused: Error {}
    private let failing = OSAllocatedUnfairLock(initialState: false)
    /// While set, `register()` throws.
    func failRegistration(_ on: Bool) { failing.withLock { $0 = on } }
    func register() throws {
        state.withLock { $0.calls.append("register") }
        if failing.withLock({ $0 }) { throw Refused() }
        state.withLock { $0.status = .enabled }
    }
    private let failingUnregister = OSAllocatedUnfairLock(initialState: false)
    func failUnregistration(_ on: Bool) { failingUnregister.withLock { $0 = on } }
    func unregister() throws {
        state.withLock { $0.calls.append("unregister") }
        if failingUnregister.withLock({ $0 }) { throw Refused() }
        state.withLock { $0.status = .notRegistered }
    }
}

/// Releases everything waiting on it; later waits pass at once.
final class Gate: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (open: false, waiters: [CheckedContinuation<Void, Never>]()))
    func wait() async {
        await withCheckedContinuation { c in
            let pass = state.withLock { s -> Bool in
                if !s.open { s.waiters.append(c) }
                return s.open
            }
            if pass { c.resume() }
        }
    }
    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.open = true
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// A disky that answers `--version`, `schema` and `stats`, and "scans" by creating the `--db` file.
/// `scan` decides the exit code of the n-th scan call (0-based); it may wait on a gate and must
/// return 5 when `cancel` fired, as disky does.
final class ScriptedRunner: DiskyProcessRunning, @unchecked Sendable {
    typealias ScanBehaviour = @Sendable (_ call: Int, _ root: String, _ cancel: CancellationSignal?) async -> Int32

    private struct Log { var scans: [String] = [], running = 0, maxRunning = 0 }
    private let log = OSAllocatedUnfairLock(initialState: Log())
    private let scan: ScanBehaviour
    private let stats: Data
    private let cleanup: (@Sendable (_ snapshot: String) -> String)?
    /// Answers `disky query`: the snapshot path and the SQL in, the JSON records out.
    private let query: (@Sendable (_ snapshot: String, _ sql: String) -> String)?

    init(stats: Data = Data(), scan: @escaping ScanBehaviour = { _, _, _ in 0 },
         query: (@Sendable (_ snapshot: String, _ sql: String) -> String)? = nil,
         cleanup: (@Sendable (_ snapshot: String) -> String)? = nil) {
        self.cleanup = cleanup
        self.stats = stats
        self.query = query
        self.scan = scan
    }

    var scannedRoots: [String] { log.withLock { $0.scans } }
    var maxConcurrentScans: Int { log.withLock { $0.maxRunning } }

    func run(_ binary: URL, _ args: [String], stderrLine: (@Sendable (String) -> Void)?,
             cancel: CancellationSignal?) async throws -> ProcessResult {
        switch args.first {
        case "--version": return ProcessResult(stdout: Data("disky 0.11.0\n".utf8), stderr: "", exitCode: 0)
        case "schema":
            return ProcessResult(stdout: Data(#"{"schema_version":1,"commands":[{"name":"cleanup","targets":[{"name":"node_modules","basenames":["node_modules"]}]}]}"#.utf8), stderr: "", exitCode: 0)
        case "cleanup":
            let snapshot = args[args.firstIndex(of: "--snapshot")! + 1]
            let json = cleanup?(snapshot) ?? #"{"applied":false,"kind":"cleanup","records":[],"summary":[],"total_bytes":0,"schema_version":1}"#
            return ProcessResult(stdout: Data(json.utf8), stderr: "", exitCode: 0)
        case "stats": return ProcessResult(stdout: stats, stderr: "", exitCode: stats.isEmpty ? 1 : 0)
        case "query":
            let snapshot = args[args.firstIndex(of: "--snapshot")! + 1]
            let records = query?(snapshot, args.last!) ?? "[]"
            return ProcessResult(stdout: Data(#"{"kind":"query","schema_version":1,"records":\#(records)}"#.utf8), stderr: "", exitCode: 0)
        case "scan":
            let db = args[args.firstIndex(of: "--db")! + 1], root = args.last!
            let call = log.withLock { l -> Int in
                l.scans.append(root)
                l.running += 1
                l.maxRunning = max(l.maxRunning, l.running)
                return l.scans.count - 1
            }
            defer { log.withLock { $0.running -= 1 } }
            FileManager.default.createFile(atPath: db, contents: Data("duckdb".utf8))
            stderrLine?(#"{"event":"start","schema_version":1}"#)
            stderrLine?(#"{"event":"progress","scanned":10,"bytes":2048,"schema_version":1}"#)
            let code = await scan(call, root, cancel)
            if code == 0 { stderrLine?(#"{"event":"done","scanned":12,"bytes":4096,"db":"\#(db)","schema_version":1}"#) }
            return ProcessResult(stdout: Data(), stderr: "", exitCode: code)
        default: return ProcessResult(stdout: Data(), stderr: "", exitCode: 2)
        }
    }
}

extension ScriptedRunner {
    /// A scan that waits on `gate`, and ends with exit 5 when it is cancelled.
    static func gated(_ gate: Gate) -> ScriptedRunner {
        ScriptedRunner { _, _, cancel in
            cancel?.onCancel { gate.open() }
            await gate.wait()
            return cancel?.isCancelled == true ? 5 : 0
        }
    }
}

/// Polls until `condition` holds (the model's work finishes on the main actor).
@MainActor
func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

/// A scratch folder under `tmp/` for a main-actor test, removed afterwards.
@MainActor
func withScratch<T>(_ body: @MainActor (URL) async throws -> T) async throws -> T {
    let dir = try TestDirectory()
    defer { dir.remove() }
    return try await body(dir.url)
}
