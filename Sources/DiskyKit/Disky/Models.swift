import Foundation

// Records of disky 0.11.0 (`disky schema --format json`, "records"); snake_case keys as disky
// prints them. Sizes are bytes.

public struct Stats: Decodable, Sendable, Equatable {
    public let totalBytes: UInt64
    public let files: UInt64
    public let dirs: UInt64
    public let avgBytes: UInt64
    public let largestBytes: UInt64
    public let partial: Bool
    public let scanDurationS: Int64?
    public let scanRoot: String?
    public let scannedAt: Date?

    enum CodingKeys: String, CodingKey {
        case totalBytes = "total_bytes", files, dirs, avgBytes = "avg_bytes",
             largestBytes = "largest_bytes", partial, scanDurationS = "scan_duration_s",
             scanRoot = "scan_root", scannedAt = "scanned_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalBytes = try c.decode(UInt64.self, forKey: .totalBytes)
        files = try c.decode(UInt64.self, forKey: .files)
        dirs = try c.decode(UInt64.self, forKey: .dirs)
        avgBytes = try c.decode(UInt64.self, forKey: .avgBytes)
        largestBytes = try c.decode(UInt64.self, forKey: .largestBytes)
        partial = try c.decode(Bool.self, forKey: .partial)
        scanDurationS = try c.decodeIfPresent(Int64.self, forKey: .scanDurationS)
        scanRoot = try c.decodeIfPresent(String.self, forKey: .scanRoot)
        scannedAt = try c.decodeRFC3339IfPresent(forKey: .scannedAt)
    }
}

public struct DirRow: Decodable, Sendable, Equatable {
    public let path: String
    public let totalSize: UInt64
    enum CodingKeys: String, CodingKey { case path, totalSize = "total_size" }
}

public struct FileRow: Decodable, Sendable, Equatable {
    public let path: String
    public let size: UInt64
    public let ext: String?
    public let mtime: Date?

    enum CodingKeys: String, CodingKey { case path, size, ext, mtime }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        size = try c.decode(UInt64.self, forKey: .size)
        ext = try c.decodeIfPresent(String.self, forKey: .ext)
        mtime = try c.decodeRFC3339IfPresent(forKey: .mtime)
    }
}

public struct ExtRow: Decodable, Sendable, Equatable {
    public let ext: String
    public let files: UInt64
    public let totalSize: UInt64
    enum CodingKeys: String, CodingKey { case ext, files, totalSize = "total_size" }
}

public struct CleanupHit: Decodable, Sendable, Equatable {
    public let path: String
    public let category: String
    public let bytes: UInt64
    public let files: UInt64
}

public struct CategorySummary: Decodable, Sendable, Equatable {
    public let category: String
    public let bytes: UInt64
    public let files: UInt64
    public let paths: UInt64
}

/// Dry-run result of `disky cleanup` (`applied` is always false; the app never applies).
public struct CleanupReport: Decodable, Sendable, Equatable {
    public let applied: Bool
    public let records: [CleanupHit]
    public let summary: [CategorySummary]
    public let totalBytes: UInt64

    enum CodingKeys: String, CodingKey { case applied, records, summary, totalBytes = "total_bytes" }

    public init(applied: Bool = false, records: [CleanupHit] = [], summary: [CategorySummary] = [],
                totalBytes: UInt64 = 0) {
        self.applied = applied
        self.records = records
        self.summary = summary
        self.totalBytes = totalBytes
    }
}

/// A cleanup category and the directory basenames it matches (`disky schema`).
public struct CleanupTarget: Decodable, Sendable, Equatable {
    public let name: String
    public let basenames: [String]

    public init(name: String, basenames: [String]) {
        self.name = name
        self.basenames = basenames
    }
}

extension KeyedDecodingContainer {
    /// disky timestamps are RFC 3339 UTC strings ("2026-12-11T20:04:02Z").
    func decodeRFC3339IfPresent(forKey key: Key) throws -> Date? {
        guard let text = try decodeIfPresent(String.self, forKey: key) else { return nil }
        let plain = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let date = try? plain.parse(text) { return date }
        if let date = try? fractional.parse(text) { return date }
        throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "not an RFC 3339 date: \(text)")
    }
}
