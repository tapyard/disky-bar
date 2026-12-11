import CryptoKit
import Darwin
import Foundation

public struct SnapshotFile: Sendable, Equatable {
    public let url: URL
    public let date: Date
    public let bytes: UInt64
    public init(url: URL, date: Date, bytes: UInt64) {
        self.url = url
        self.date = date
        self.bytes = bytes
    }
}

public enum SnapshotStoreError: Error, Equatable {
    /// The file is not a `.<uuid>.partial.db` inside this root's folder of the store.
    case notAPartial(URL)
    /// DuckDB did not checkpoint: the scan is not whole, so it is not published.
    case walRemains(URL)
    case renameFailed(errno: Int32)
    /// The store folder or a root's folder is a symlink (or not a folder): never followed.
    case notARealDirectory(URL)
}

/// The app's own snapshot files (R4): `<base>/<root-key>/<yyyy-MM-dd_HH-mm-ss>[-N].db`, UTC.
/// A scan writes to `.<uuid>.partial.db`; only `publish` makes it a snapshot, atomically, and a
/// final name is never written twice (disky would drop the tables of an existing file).
public struct SnapshotStore: Sendable {
    public let base: URL

    public init(base: URL) { self.base = base }

    /// `~/Library/Application Support/DiskyBar/snapshots`.
    public init() {
        self.init(base: URL.applicationSupportDirectory.appending(path: "DiskyBar/snapshots", directoryHint: .isDirectory))
    }

    /// Last path component (sanitised) + `-` + first 8 hex of SHA-256 of the standardized path.
    public func rootKey(for root: URL) -> String {
        let path = root.standardizedFileURL.path
        let last = URL(fileURLWithPath: path).lastPathComponent
        var name = String(String.UnicodeScalarView(last.unicodeScalars.map { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "-_.".unicodeScalars.contains(scalar)) ? scalar : "_"
        }).prefix(40))
        if name.hasPrefix(".") { name = "_" + name.dropFirst() }
        if name.isEmpty || last == "/" { name = "root" }
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(name)-\(hash)"
    }

    public func directory(for root: URL) -> URL {
        base.appending(path: rootKey(for: root), directoryHint: .isDirectory)
    }

    /// A fresh `.<uuid>.partial.db` path (not created: DuckDB wants to create the file itself)
    /// in the root's folder, which is created.
    public func partialSnapshotURL(root: URL) throws -> URL {
        let dir = directory(for: root)
        try requireRealDirectory(base)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try requireRealDirectory(base)
        try requireRealDirectory(dir)
        return dir.appending(path: ".\(UUID().uuidString).partial.db", directoryHint: .notDirectory)
    }

    /// Renames the finished partial to `<scannedAt>.db` with `renamex_np(RENAME_EXCL)`; on
    /// `EEXIST` the name gets `-2`, `-3`, … Refuses when a `.wal` sidecar remains.
    public func publish(partial: URL, root: URL, scannedAt: Date) throws -> SnapshotFile {
        let dir = directory(for: root)
        try requireRealDirectory(base)
        try requireRealDirectory(dir)
        guard Self.isPartialName(partial.lastPathComponent),
              partial.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path,
              Self.fileType(partial) == S_IFREG
        else { throw SnapshotStoreError.notAPartial(partial) }
        guard !FileManager.default.fileExists(atPath: partial.path + ".wal") else {
            throw SnapshotStoreError.walRemains(partial)
        }
        let date = Date(timeIntervalSince1970: scannedAt.timeIntervalSince1970.rounded(.down))
        for suffix in 1...1000 {
            let target = dir.appending(path: Self.fileName(date: date, suffix: suffix), directoryHint: .notDirectory)
            if renamex_np(partial.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                return SnapshotFile(url: target, date: date, bytes: Self.size(of: target))
            }
            guard errno == EEXIST else { throw SnapshotStoreError.renameFailed(errno: errno) }
        }
        throw SnapshotStoreError.renameFailed(errno: EEXIST)
    }

    /// Removes one partial and its sidecars (`.<uuid>.partial.db*`): a failed or cancelled scan.
    public func discardPartial(_ partial: URL) throws {
        let dir = partial.deletingLastPathComponent()
        guard Self.isPartialName(partial.lastPathComponent),
              dir.deletingLastPathComponent().standardizedFileURL.path == base.standardizedFileURL.path
        else { throw SnapshotStoreError.notAPartial(partial) }
        try requireRealDirectory(base)
        try requireRealDirectory(dir)
        // Gone already is fine; a symlink or anything else that is not a plain file is not ours.
        if let type = Self.fileType(partial), type != S_IFREG { throw SnapshotStoreError.notAPartial(partial) }
        let name = partial.lastPathComponent
        for file in try contents(of: dir)
        where (file.lastPathComponent == name || file.lastPathComponent.hasPrefix(name + ".")) && Self.fileType(file) == S_IFREG {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Launch time: removes every `.*.partial.db*` (and sidecar) a crashed scan left behind.
    public func removePartials() throws {
        for dir in try rootFolders() {
            // Regular files only: removeItem would delete a directory with a partial-looking name recursively.
            for file in try contents(of: dir) where Self.isPartialFamily(file.lastPathComponent) && Self.fileType(file) == S_IFREG {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Final snapshots of a root, newest first; only names that parse (partials never appear).
    public func snapshots(root: URL) throws -> [SnapshotFile] {
        let dir = directory(for: root)
        try requireRealDirectory(base)
        try requireRealDirectory(dir)
        return try finals(in: dir).map(\.file)
    }

    /// Snapshots beyond the `keep` newest of a root (at least the newest is always kept).
    public func retentionCandidates(root: URL, keep: Int) throws -> [SnapshotFile] {
        Array(try snapshots(root: root).dropFirst(max(keep, 1)))
    }

    /// Size of all final snapshots of all roots.
    public func totalBytes() throws -> UInt64 {
        try rootFolders().reduce(0) { total, dir in
            total + (try finals(in: dir).reduce(0) { $0 + $1.file.bytes })
        }
    }

    // MARK: - names

    /// `2026-12-11_20-04-02.db`, `2026-12-11_20-04-02-2.db` (suffix ≥ 2). UTC: the order must not
    /// change with the time zone or daylight saving.
    public static func fileName(date: Date, suffix: Int = 1) -> String {
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let stamp = String(format: "%04d-%02d-%02d_%02d-%02d-%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
        return stamp + (suffix > 1 ? "-\(suffix)" : "") + ".db"
    }

    /// Parses a final snapshot name; nil for anything else. Retention and the pruner use this.
    public static func parse(fileName: String) -> (date: Date, suffix: Int)? {
        guard let m = fileName.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})_(\d{2})-(\d{2})-(\d{2})(?:-(\d+))?\.db/) else { return nil }
        let suffix = m.7.flatMap { Int($0) } ?? 1
        var parts = DateComponents()
        parts.year = Int(m.1); parts.month = Int(m.2); parts.day = Int(m.3)
        parts.hour = Int(m.4); parts.minute = Int(m.5); parts.second = Int(m.6)
        // The calendar is lenient (month 13 rolls over): accept only what formats back to the name.
        guard let date = utc.date(from: parts), self.fileName(date: date, suffix: suffix) == fileName else { return nil }
        return (date, suffix)
    }

    private static let partialSuffix = Array(".partial.db".utf8)
    /// "." + 36-character UUID + ".partial.db"
    private static let partialNameLength = 1 + 36 + 11

    /// Exactly `.<UUID>.partial.db`. Byte-wise: a `Character` with a combining mark is not what it looks like.
    static func isPartialName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        return bytes.count == partialNameLength && hasPartialShape(bytes)
    }

    /// A partial or one of its sidecars (`.<UUID>.partial.db.wal`).
    static func isPartialFamily(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        return bytes.count >= partialNameLength && hasPartialShape(bytes) && (bytes.count == partialNameLength || bytes[partialNameLength] == UInt8(ascii: "."))
    }

    private static func hasPartialShape(_ bytes: [UInt8]) -> Bool {
        let uuid = bytes[1..<37]
        return bytes[0] == UInt8(ascii: ".") && Array(bytes[37..<partialNameLength]) == partialSuffix
            && uuid.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x66) || $0 == UInt8(ascii: "-") })
            && UUID(uuidString: String(decoding: uuid, as: UTF8.self)) != nil
    }

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    // MARK: - files

    /// `S_IFREG`, `S_IFDIR`, `S_IFLNK`, … of the item itself (never followed); nil if absent.
    private static func fileType(_ url: URL) -> mode_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    /// A missing folder is fine (nothing there yet); a symlink or a file in its place is refused.
    private func requireRealDirectory(_ url: URL) throws {
        if let type = Self.fileType(url), type != S_IFDIR { throw SnapshotStoreError.notARealDirectory(url) }
    }

    /// The root-key folders in the store; a symlink among them is refused, plain files are skipped.
    private func rootFolders() throws -> [URL] {
        try requireRealDirectory(base)
        return try contents(of: base).filter { url in
            guard let type = Self.fileType(url), type != S_IFREG else { return false }
            guard type == S_IFDIR else { throw SnapshotStoreError.notARealDirectory(url) }
            return true
        }
    }

    private func contents(of dir: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    }

    private func finals(in dir: URL) throws -> [(file: SnapshotFile, suffix: Int)] {
        try contents(of: dir).compactMap { url -> (SnapshotFile, Int)? in
            guard let (date, suffix) = Self.parse(fileName: url.lastPathComponent),
                  Self.fileType(url) == S_IFREG else { return nil }
            return (SnapshotFile(url: url, date: date, bytes: Self.size(of: url)), suffix)
        }
        .sorted { ($0.0.date, $0.1) > ($1.0.date, $1.1) }
        .map { (file: $0.0, suffix: $0.1) }
    }

    private static func size(of url: URL) -> UInt64 {
        UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}
