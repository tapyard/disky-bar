import Foundation

/// The only place in the app that builds SQL (R3a). `disky query` runs on a read-write snapshot,
/// so every statement is one fixed `SELECT` template; the only inputs are paths and integers.
///
/// - A path is embedded as a single-quoted literal with `'` doubled; a `;` inside a path is
///   written as `chr(59)`, so no built statement contains `;`.
/// - A path containing NUL, `\n` or `\r`, or one not starting with `/`, is rejected (throws).
/// - Trailing slashes are dropped (`/a/b/` → `/a/b`; `/` stays `/`).
/// - `LIKE` prefixes escape `\`, `%`, `_` and use `ESCAPE '\'`.
/// - "Under a folder" is always `path = '<f>' OR path LIKE '<f>/%'`; each excluded mount point
///   `m` (a foreign mount point, R3a) drops the exact row and its descendants:
///   `path <> '<m>' AND path NOT LIKE '<m>/%'`.
/// - `physical`: size on disk, `COALESCE(physical_size, size)`; otherwise logical `size`.
public enum DiskQuery {
    /// `ExtensionRow.ext` of files without an extension. disky never records an empty extension
    /// (it needs at least one character after the dot), so this cannot collide with a real one.
    public static let noExtension = ""

    /// Each direct child of `folder` (files directly in it too) with the cumulative size and file
    /// count of everything under it, largest first. Rows: `FolderChildRow`.
    public static func children(of folder: String, excluding: [String], physical: Bool, limit: Int) throws -> SafeSQL {
        let prefix = try literal(childPrefix(of: normalized(folder)))
        let like = try likePrefix(normalized(folder))
        return try statement("""
            SELECT \(prefix) || split_part(rest, '/', 1) AS path, \
            COALESCE(SUM(b), 0) AS bytes, \
            COUNT(*) FILTER (WHERE NOT is_dir) AS files, \
            bool_or(is_dir OR strpos(rest, '/') > 0) AS is_directory \
            FROM (SELECT substr(path, length(\(prefix)) + 1) AS rest, is_dir, \
            CASE WHEN is_dir THEN 0 ELSE \(size(physical)) END AS b \
            FROM files WHERE path LIKE \(like) ESCAPE '\\'\(exclusions(excluding))) \
            WHERE rest <> '' \
            GROUP BY split_part(rest, '/', 1) \
            ORDER BY bytes DESC, path \
            LIMIT \(checked(limit))
            """)
    }

    /// The largest files under `root`. Rows: `TopFileRow`.
    public static func topFiles(under root: String, excluding: [String], physical: Bool, limit: Int) throws -> SafeSQL {
        try statement("""
            SELECT path, \(size(physical)) AS size, mtime FROM files \
            WHERE is_dir = false AND \(under(root))\(exclusions(excluding)) \
            ORDER BY size DESC, path \
            LIMIT \(checked(limit))
            """)
    }

    /// File count and size per extension under `root`, largest first. Rows: `ExtensionRow`.
    public static func extensions(under root: String, excluding: [String], physical: Bool, limit: Int) throws -> SafeSQL {
        try statement("""
            SELECT COALESCE(ext, \(literal(noExtension))) AS ext, COUNT(*) AS files, \
            COALESCE(SUM(\(size(physical))), 0) AS bytes FROM files \
            WHERE is_dir = false AND \(under(root))\(exclusions(excluding)) \
            GROUP BY COALESCE(ext, \(literal(noExtension))) \
            ORDER BY bytes DESC, ext \
            LIMIT \(checked(limit))
            """)
    }

    /// Size and file count of everything under `root`; one row, `0` when nothing matches.
    /// Rows: `TotalsRow`.
    public static func totals(under root: String, excluding: [String], physical: Bool) throws -> SafeSQL {
        try statement("""
            SELECT COALESCE(SUM(\(size(physical))), 0) AS bytes, COUNT(*) AS files FROM files \
            WHERE is_dir = false AND \(under(root))\(exclusions(excluding))
            """)
    }

    /// Files and/or folders under `folder` whose name matches every term (search, S2), in `sort`
    /// order. A plain term is a substring of the name, a term with `*` or `?` a glob on the whole
    /// name; each is matched in its NFC and NFD forms (APFS keeps names as they were written).
    /// Case-insensitive compares `lower(name)` with `lower(pattern)`. A folder's size is `0`.
    /// The name test comes first: DuckDB filters in that order, and names are short (0.8 s
    /// instead of 1.2 s on 11 M files). Rows: `SearchRow`.
    public static func search(under folder: String, excluding: [String], physical: Bool, terms: [SearchTerm],
                              caseSensitive: Bool, kind: SearchKind, sort: SearchSort, limit: Int) throws -> SafeSQL {
        guard !terms.isEmpty else { throw DiskQueryError.emptySearch }
        let matches = try terms.map { try match($0, caseSensitive: caseSensitive) }.joined(separator: " AND ")
        let kindClause = switch kind {
        case .files: " AND is_dir = false"
        case .folders: " AND is_dir = true"
        case .all: ""
        }
        return try statement("""
            SELECT path, CASE WHEN is_dir THEN 0 ELSE \(size(physical)) END AS bytes, mtime, is_dir, \
            lower(name) AS sort_name FROM files \
            WHERE \(matches)\(kindClause) AND \(under(folder))\(exclusions(excluding)) \
            ORDER BY \(order(sort)) \
            LIMIT \(checked(limit))
            """)
    }

    // MARK: - building blocks

    private static func size(_ physical: Bool) -> String {
        physical ? "COALESCE(physical_size, size)" : "size"
    }

    private static func under(_ folder: String) throws -> String {
        let folder = try normalized(folder)
        return "(path = \(try literal(folder)) OR path LIKE \(try likePrefix(folder)) ESCAPE '\\')"
    }

    private static func exclusions(_ mounts: [String]) throws -> String {
        try mounts.map { mount in
            let mount = try normalized(mount)
            return " AND path <> \(try literal(mount)) AND path NOT LIKE \(try likePrefix(mount)) ESCAPE '\\'"
        }.joined()
    }

    private static func match(_ term: SearchTerm, caseSensitive: Bool) throws -> String {
        try rejectControl(term.text)
        guard !term.text.isEmpty, !term.text.unicodeScalars.contains("/") else { throw DiskQueryError.unsafeTerm(term.text) }
        var forms: [String] = []
        for form in [term.text.precomposedStringWithCanonicalMapping, term.text.decomposedStringWithCanonicalMapping]
        where !forms.contains(where: { $0.unicodeScalars.elementsEqual(form.unicodeScalars) }) {
            forms.append(form)
        }
        let column = caseSensitive ? "name" : "lower(name)"
        let tests = try forms.map { form in
            let pattern = try literal(namePattern(form, glob: term.isGlob))
            return "\(column) LIKE \(caseSensitive ? pattern : "lower(\(pattern))") ESCAPE '\\'"
        }
        return "(" + tests.joined(separator: " OR ") + ")"
    }

    /// `LIKE` pattern of a name: `\`, `%`, `_` escaped; a glob's `*` and `?` become `%` and `_`,
    /// a plain term is wrapped in `%…%`.
    private static func namePattern(_ text: String, glob: Bool) -> String {
        var pattern = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            switch c {
            case "\\", "%", "_": pattern.append("\\"); pattern.append(c)
            case "*" where glob: pattern.append("%")
            case "?" where glob: pattern.append("_")
            default: pattern.append(c)
            }
        }
        return glob ? String(pattern) : "%" + String(pattern) + "%"
    }

    private static func order(_ sort: SearchSort) -> String {
        switch sort {
        case .sizeDescending: "is_dir, bytes DESC, path"
        case .sizeAscending: "is_dir, bytes, path"
        case .nameAscending: "sort_name, path"
        case .nameDescending: "sort_name DESC, path DESC"
        case .newest: "mtime DESC NULLS LAST, path"
        case .oldest: "mtime ASC NULLS LAST, path"
        case .path: "path"
        }
    }

    /// `/a/b` → `/a/b/`, `/` → `/`: what every path strictly under the folder starts with.
    private static func childPrefix(of folder: String) -> String {
        folder == "/" ? "/" : folder + "/"
    }

    /// `LIKE` pattern matching every path strictly under `folder`.
    private static func likePrefix(_ folder: String) throws -> String {
        var pattern = String.UnicodeScalarView()
        for c in childPrefix(of: folder).unicodeScalars {
            if c == "\\" || c == "%" || c == "_" { pattern.append("\\") }
            pattern.append(c)
        }
        return try literal(String(pattern) + "%")
    }

    /// A single-quoted SQL string literal: `'` doubled, `;` as `chr(59)`. Per Unicode scalar:
    /// a `'` followed by a combining mark is one `Character` but still ends a SQL literal.
    private static func literal(_ text: String) throws -> String {
        try rejectControl(text)
        var out = String.UnicodeScalarView("'".unicodeScalars)
        for c in text.unicodeScalars {
            switch c {
            case "'": out.append(contentsOf: "''".unicodeScalars)
            case ";": out.append(contentsOf: "' || chr(59) || '".unicodeScalars)
            default: out.append(c)
            }
        }
        out.append("'")
        return String(out)
    }

    private static func normalized(_ path: String) throws -> String {
        try rejectControl(path)
        guard path.utf8.first == UInt8(ascii: "/") else { throw DiskQueryError.relativePath(path) }
        var path = path
        while path.unicodeScalars.count > 1 && path.unicodeScalars.last == "/" { path.unicodeScalars.removeLast() }
        return path
    }

    private static func rejectControl(_ text: String) throws {
        if text.unicodeScalars.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) {
            throw DiskQueryError.unsafePath(text)
        }
    }

    private static func checked(_ limit: Int) throws -> Int {
        guard limit > 0 else { throw DiskQueryError.invalidLimit(limit) }
        return limit
    }

    /// Last line of defence: one SELECT, nothing that could end it or start another.
    private static func statement(_ text: String) throws -> SafeSQL {
        guard text.hasPrefix("SELECT "), !text.unicodeScalars.contains(";") else { throw DiskQueryError.unsafeStatement }
        return SafeSQL(text: text)
    }
}

public enum DiskQueryError: Error, Equatable {
    /// A path with NUL, newline or carriage return: never embedded in SQL.
    case unsafePath(String)
    case relativePath(String)
    case invalidLimit(Int)
    case unsafeStatement
    /// A search term that is empty or holds `/` (names never do).
    case unsafeTerm(String)
    case emptySearch
}

/// A direct child of a folder (`DiskQuery.children`): `path` = folder + `/` + child name.
public struct FolderChildRow: Decodable, Sendable, Equatable {
    public let path: String
    public let bytes: FlexUInt64
    /// Files under the child (1 for a file itself).
    public let files: FlexUInt64
    public let isDirectory: Bool
    enum CodingKeys: String, CodingKey { case path, bytes, files, isDirectory = "is_directory" }
}

/// A file of `DiskQuery.topFiles`; `mtime` in unix seconds, nil when disky could not read it.
public struct TopFileRow: Decodable, Sendable, Equatable {
    public let path: String
    public let size: FlexUInt64
    public let mtime: FlexUInt64?
}

/// An extension of `DiskQuery.extensions` (`DiskQuery.noExtension` for files without one).
public struct ExtensionRow: Decodable, Sendable, Equatable {
    public let ext: String
    public let files: FlexUInt64
    public let bytes: FlexUInt64
}

/// `DiskQuery.totals`: files only (directories count nothing).
public struct TotalsRow: Decodable, Sendable, Equatable {
    public let bytes: FlexUInt64
    public let files: FlexUInt64
}

/// An item of `DiskQuery.search`: `bytes` is 0 for a folder; `sortName` is DuckDB's `lower(name)`,
/// so results of several roots merge in exactly the order the statement sorted them.
public struct SearchRow: Decodable, Sendable, Equatable {
    public let path: String
    public let bytes: FlexUInt64
    public let mtime: FlexUInt64?
    public let isDir: Bool
    public let sortName: String
    enum CodingKeys: String, CodingKey { case path, bytes, mtime, isDir = "is_dir", sortName = "sort_name" }

    public init(path: String, bytes: UInt64, mtime: UInt64?, isDir: Bool, sortName: String) {
        self.path = path
        self.bytes = FlexUInt64(value: bytes)
        self.mtime = mtime.map { FlexUInt64(value: $0) }
        self.isDir = isDir
        self.sortName = sortName
    }
}
