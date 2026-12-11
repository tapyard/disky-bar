import Darwin
import Foundation

/// A cleanup hit the person checked for removal (from a dry-run `disky cleanup` of `scanRoot`).
public struct RemovalCandidate: Sendable, Hashable {
    public let path: String
    public let category: String
    public let bytes: UInt64
    public let scanRoot: URL
    public let snapshotDate: Date

    public init(path: String, category: String, bytes: UInt64, scanRoot: URL, snapshotDate: Date) {
        self.path = path
        self.category = category
        self.bytes = bytes
        self.scanRoot = scanRoot
        self.snapshotDate = snapshotDate
    }
}

public enum RemovalRejection: Sendable, Equatable {
    /// Not absolute and standardized, or not strictly inside the scan root (also after resolving
    /// symlinks of the root and of the item's parent).
    case notInsideRoot
    case missing
    case notDirectory
    /// The item, or the scan root itself, is a symbolic link.
    case symlink
    /// The basename is not one of its category's basenames.
    case basenameMismatch
    /// One of disky's protected substrings, or home, `/`, `/System`, `/Library`, `/Applications`,
    /// `/Users`, or a volume root.
    case protectedPath
    case snapshotTooOld
    case unknownCategory
}

/// disky 0.11.0 `ALWAYS_SKIP_SUBSTRINGS` (src/cleanup.rs): paths it never offers for cleanup.
/// Copied, not read from disky: the app re-checks them itself before every move.
let diskyProtectedSubstrings = [
    "/.cargo/registry/", "/.cargo/git/", "/.rustup/",
    "/.npm/", "/.pnpm-store/", "/.yarn/cache/",
    "/site-packages/", "/.cache/pip/", "/.cache/uv/",
    "/Library/Caches/", "/Library/Group Containers/", "/Library/Application Support/",
    "/.vscode/extensions/", "/.windsurf/extensions/", "/.antigravity/",
]

/// R5a: the re-check of one candidate on disk *now*, right before its move.
public struct RemovalCheck: Sendable {
    let targets: [CleanupTarget]
    let maxSnapshotAge: TimeInterval
    let home: String

    public init(targets: [CleanupTarget], maxSnapshotAge: TimeInterval = 86_400) {
        self.init(targets: targets, maxSnapshotAge: maxSnapshotAge, home: NSHomeDirectory())
    }

    /// Tests inject the home folder.
    init(targets: [CleanupTarget], maxSnapshotAge: TimeInterval, home: String) {
        self.targets = targets
        self.maxSnapshotAge = maxSnapshotAge
        self.home = home
    }

    /// nil when the candidate may be moved now; otherwise why not.
    public func verify(_ c: RemovalCandidate, now: Date) -> RemovalRejection? {
        guard let target = targets.first(where: { $0.name == c.category }) else { return .unknownCategory }

        // 1. Absolute, standardized, strictly inside the root as written (disky's paths start
        //    with the root it scanned).
        let path = c.path, root = c.scanRoot.path
        guard Self.isStandardAbsolute(path), Self.isStandardAbsolute(root),
              Self.isStrictlyInside(path, root)
        else { return .notInsideRoot }
        var parts = Self.components(path)
        let name = parts.removeLast()
        let parent = parts == [""] ? "/" : parts.joined(separator: "/")

        // 2. lstat: an existing directory, not a symlink; the root is not a symlink either.
        guard let item = Self.lstat(path) else { return .missing }
        if item.st_mode & S_IFMT == S_IFLNK { return .symlink }
        guard item.st_mode & S_IFMT == S_IFDIR else { return .notDirectory }
        guard let rootInfo = Self.lstat(root) else { return .missing }
        if rootInfo.st_mode & S_IFMT == S_IFLNK { return .symlink }

        // 1 (resolved). The parent, with every symlink resolved, is still inside the resolved root.
        guard let realRoot = Self.realpath(root), let realParent = Self.realpath(parent) else { return .missing }
        guard realParent.utf8.elementsEqual(realRoot.utf8) || Self.isStrictlyInside(realParent, realRoot) else { return .notInsideRoot }
        let resolved = Self.childPrefix(realParent) + name

        // 3. The basename of its category.
        guard target.basenames.contains(name) else { return .basenameMismatch }

        // 4. Protected places.
        let protected = ["/", "/System", "/Library", "/Applications", "/Users", home, Self.realpath(home) ?? home]
        for p in [path, resolved] {
            let bytes = Data((p + "/").utf8)
            if protected.contains(p) || diskyProtectedSubstrings.contains(where: { bytes.range(of: Data($0.utf8)) != nil }) {
                return .protectedPath
            }
        }
        // A volume root: another device than its parent, or a mount point in the mount table (the
        // volumes of one APFS group, e.g. `/System/Volumes/Data`, share one `st_dev`).
        guard let parentInfo = Self.lstat(realParent), parentInfo.st_dev == item.st_dev,
              let mount = Self.mountPoint(of: resolved), mount != resolved, mount != path
        else { return .protectedPath }

        // 5. The snapshot that listed it is recent (a clock set back counts as too old).
        let age = now.timeIntervalSince(c.snapshotDate)
        guard age >= 0 && age <= maxSnapshotAge else { return .snapshotTooOld }
        return nil
    }

    // MARK: - helpers (Remover uses the same path rules)

    /// `/a/b` (no empty, `.` or `..` component, no trailing slash, no NUL) or `/`.
    static func isStandardAbsolute(_ path: String) -> Bool {
        guard path.utf8.first == UInt8(ascii: "/"), !path.utf8.contains(0) else { return false }
        if path == "/" { return true }
        return !components(String(path.unicodeScalars.dropFirst())).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    static func childPrefix(_ folder: String) -> String { folder == "/" ? "/" : folder + "/" }

    /// Split at every `/` byte, as the kernel does (`Character`-wise splitting misses a `/`
    /// followed by a combining mark).
    static func components(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Byte-wise (Swift's `hasPrefix` treats canonically equivalent Unicode as equal).
    static func isStrictlyInside(_ path: String, _ folder: String) -> Bool {
        let prefix = childPrefix(folder).utf8
        return path.utf8.count > prefix.count && path.utf8.starts(with: prefix)
    }

    static func lstat(_ path: String) -> stat? {
        var info = stat()
        return Darwin.lstat(path, &info) == 0 ? info : nil
    }

    /// The mount point of the volume holding `path` (`statfs`), nil when unknown.
    static func mountPoint(of path: String) -> String? {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return nil }
        return withUnsafeBytes(of: fs.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    static func realpath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
