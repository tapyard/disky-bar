import Foundation
import os

public struct DiskyBinary: Sendable, Equatable {
    public let url: URL
    public let version: String
    public init(url: URL, version: String) {
        self.url = url
        self.version = version
    }
}

/// Typed access to the installed `disky`. Every call passes `--format json` explicitly and
/// reads only JSON. It never asks disky to apply a cleanup, so nothing here can remove a file.
/// Cancelling the calling task sends SIGINT to disky (and throws `.cancelled`).
public struct DiskyClient: Sendable {
    private let binary: DiskyBinary
    private let runner: any DiskyProcessRunning
    private let physical: Bool

    /// `physical`: report size on disk (`--physical`: stats, dirs, top, ext).
    public init(binary: DiskyBinary, runner: any DiskyProcessRunning, physical: Bool) {
        self.binary = binary
        self.runner = runner
        self.physical = physical
    }

    /// `db` must not exist (even as a dangling symlink): disky drops the tables of an existing
    /// file. Use `SnapshotStore.partialSnapshotURL`; publishing the result is the caller's job.
    public func scan(root: URL, db: URL,
                     progress: @escaping @Sendable (ScanProgress) -> Void) async throws -> ScanResult {
        var existing = stat()
        guard lstat(db.path, &existing) != 0, errno == ENOENT else {
            throw DiskyError(kind: .usage, title: "the scan database already exists", detail: db.path)
        }
        let done = OSAllocatedUnfairLock<ScanProgress?>(initialState: nil)
        _ = try await exec(["scan", "--format", "json", "--db", db.path, root.path]) { line in
            switch ScanEvent.parse(line) {
            case .progress(let p): progress(p)
            case .done(let p): done.withLock { $0 = p }
            case .start, nil: break
            }
        }
        guard let final = done.withLock({ $0 }) else {
            throw DiskyError.decode("the scan ended without a done event")
        }
        return ScanResult(db: db, scanned: final.scanned, bytes: final.bytes)
    }

    public func stats(_ snapshot: URL) async throws -> Stats {
        let out = try await exec(["stats", "--format", "json"] + sizeFlag + ["--snapshot", snapshot.path])
        return try Self.decodeRecord(Stats.self, from: out.stdout)
    }

    public func dirs(_ snapshot: URL, limit: Int) async throws -> [DirRow] {
        try await records("dirs", snapshot, limit: limit)
    }

    public func top(_ snapshot: URL, limit: Int) async throws -> [FileRow] {
        try await records("top", snapshot, limit: limit)
    }

    public func ext(_ snapshot: URL, limit: Int) async throws -> [ExtRow] {
        try await records("ext", snapshot, limit: limit)
    }

    /// Dry run. Always passes `--limit` (disky's default is 100); no categories → nothing to find.
    public func cleanup(_ snapshot: URL, targets: [String], limit: Int) async throws -> CleanupReport {
        guard !targets.isEmpty else { return CleanupReport() }
        let out = try await exec(["cleanup", "--format", "json", "--snapshot", snapshot.path,
                                  "--target", targets.joined(separator: ","), "--limit", String(limit)])
        let report = try Self.decode(CleanupReport.self, from: out.stdout)
        guard !report.applied else { throw DiskyError.decode("cleanup reported applied: true on a dry run") }
        return report
    }

    public func cleanupTargets() async throws -> [CleanupTarget] {
        struct Schema: Decodable {
            struct Command: Decodable {
                let name: String
                let targets: [CleanupTarget]?
            }
            let commands: [Command]
        }
        let out = try await exec(["schema", "--format", "json"])
        let schema = try Self.decode(Schema.self, from: out.stdout)
        guard let targets = schema.commands.first(where: { $0.name == "cleanup" })?.targets else {
            throw DiskyError.decode("`disky schema` lists no cleanup targets")
        }
        return targets
    }

    /// Runs a `SafeSQL` statement. `disky query` can modify the snapshot (it runs every statement
    /// of the text), so only one SELECT is accepted here: no `;` at all. `DiskQuery` writes a
    /// semicolon inside a literal as `chr(59)`.
    public func query<Row: Decodable & Sendable>(_ snapshot: URL, _ sql: SafeSQL, limit: Int,
                                                 as: Row.Type) async throws -> [Row] {
        guard Self.isSingleSelect(sql.text) else {
            throw DiskyError(kind: .usage, title: "only a single SELECT statement is allowed", detail: sql.text)
        }
        let out = try await exec(["query", "--format", "json", "--snapshot", snapshot.path,
                                  "--limit", String(limit), sql.text])
        return try Self.decodeEnvelope([Row].self, from: out.stdout)
    }

    /// Byte-wise on purpose: a `Character` such as `;` + a combining mark is not `";"` but still
    /// contains the byte 0x3B, which DuckDB reads as a statement separator.
    static func isSingleSelect(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard !bytes.contains(UInt8(ascii: ";")) else { return false }
        let start = bytes.firstIndex { !" \t\n\r\u{0B}\u{0C}".utf8.contains($0) } ?? bytes.endIndex
        let keyword = Array("SELECT".utf8)
        guard bytes.count >= start + keyword.count,
              zip(bytes[start...], keyword).allSatisfy({ $0.uppercased == $1 }) else { return false }
        // The keyword must end there: not `SELECTED`, not `SELECT_x`, not `SELECT` + a non-ASCII letter.
        guard let next = bytes[(start + keyword.count)...].first else { return true }
        return !(next >= 0x80 || next == UInt8(ascii: "_") || (next >= 0x30 && next <= 0x39)
                 || (next | 0x20 >= UInt8(ascii: "a") && next | 0x20 <= UInt8(ascii: "z")))
    }

    // MARK: - plumbing

    private var sizeFlag: [String] { physical ? ["--physical"] : [] }

    private func records<Row: Decodable>(_ command: String, _ snapshot: URL, limit: Int) async throws -> [Row] {
        let out = try await exec([command, "--format", "json"] + sizeFlag
                                 + ["--snapshot", snapshot.path, "--limit", String(limit)])
        return try Self.decodeEnvelope([Row].self, from: out.stdout)
    }

    /// Runs disky; a non-zero exit becomes a `DiskyError` (`.cancelled` when the task was cancelled).
    private func exec(_ args: [String],
                      stderrLine: (@Sendable (String) -> Void)? = nil) async throws -> ProcessResult {
        let signal = CancellationSignal(killAfter: 10)
        let result = try await withTaskCancellationHandler {
            try await runner.run(binary.url, args, stderrLine: stderrLine, cancel: signal)
        } onCancel: {
            signal.cancel()
        }
        guard result.exitCode == 0 else {
            throw signal.isCancelled ? DiskyError.cancelled : DiskyError.fromExit(result.exitCode, stderr: result.stderr)
        }
        return result
    }

    /// Every disky document carries `"schema_version": 1`; missing, null, another type or value is refused.
    private struct SchemaVersion: Decodable { let schema_version: Int }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            guard let version = try? JSONDecoder().decode(SchemaVersion.self, from: data).schema_version else {
                throw DiskyError.decode("missing or invalid schema_version")
            }
            guard version == 1 else { throw DiskyError.decode("unsupported schema_version \(version)") }
            return try JSONDecoder().decode(type, from: data)
        } catch let error as DiskyError {
            throw error
        } catch {
            throw DiskyError.decode(String(describing: error))
        }
    }

    private struct Envelope<Records: Decodable>: Decodable { let records: Records }
    private struct SingleRecord<Record: Decodable>: Decodable { let record: Record }

    static func decodeEnvelope<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decode(Envelope<T>.self, from: data).records
    }

    static func decodeRecord<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decode(SingleRecord<T>.self, from: data).record
    }
}

private extension UInt8 {
    var uppercased: UInt8 { self >= UInt8(ascii: "a") && self <= UInt8(ascii: "z") ? self - 32 : self }
}
