import Foundation

public struct ScanProgress: Sendable, Equatable {
    public let scanned: UInt64
    public let bytes: UInt64
    public init(scanned: UInt64, bytes: UInt64) {
        self.scanned = scanned
        self.bytes = bytes
    }
}

public struct ScanResult: Sendable, Equatable {
    public let db: URL
    public let scanned: UInt64
    public let bytes: UInt64
    public init(db: URL, scanned: UInt64, bytes: UInt64) {
        self.db = db
        self.scanned = scanned
        self.bytes = bytes
    }
}

/// One NDJSON line `disky scan` writes to stderr when stderr is a pipe.
enum ScanEvent: Equatable {
    case start
    case progress(ScanProgress)
    case done(ScanProgress)

    private struct Line: Decodable {
        let event: String
        let schema_version: Int?
        let scanned: UInt64?
        let bytes: UInt64?
    }

    /// nil for anything that is not a well-formed scan event of schema 1 (an error document,
    /// noise, a progress or done line without both counters).
    static func parse(_ line: String) -> ScanEvent? {
        guard line.first == "{", let l = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)),
              l.schema_version == 1 else { return nil }
        if l.event == "start" { return .start }
        guard let scanned = l.scanned, let bytes = l.bytes else { return nil }
        switch l.event {
        case "progress": return .progress(ScanProgress(scanned: scanned, bytes: bytes))
        case "done": return .done(ScanProgress(scanned: scanned, bytes: bytes))
        default: return nil
        }
    }
}
