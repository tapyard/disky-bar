import Foundation

/// One word of a search query (S2). With `*` or `?` it is a glob on the whole name, otherwise a
/// substring of the name.
public struct SearchTerm: Equatable, Hashable, Sendable {
    public let text: String

    public init(_ text: String) { self.text = text }

    public var isGlob: Bool { text.unicodeScalars.contains { $0 == "*" || $0 == "?" } }

    /// Whitespace separates terms (all must match); `"…"` keeps spaces inside one term.
    public static func parse(_ query: String) -> [SearchTerm] {
        var terms: [SearchTerm] = []
        var current = ""
        var quoted = false
        for c in query {
            if c == "\"" {
                quoted.toggle()
            } else if c.isWhitespace && !quoted {
                if !current.isEmpty { terms.append(SearchTerm(current)) }
                current = ""
            } else {
                current.append(c)
            }
        }
        if !current.isEmpty { terms.append(SearchTerm(current)) }
        return terms
    }

    /// A term that can never be part of a name: `/`, NUL, a line break.
    public var isValid: Bool {
        !text.isEmpty && !text.unicodeScalars.contains { $0 == "/" || $0 == "\0" || $0 == "\n" || $0 == "\r" }
    }

    /// Enough to search: 2 characters in all, or any glob.
    public static func isSearchable(_ terms: [SearchTerm]) -> Bool {
        !terms.isEmpty && (terms.contains(where: \.isGlob) || terms.reduce(0) { $0 + $1.text.count } >= 2)
    }
}

public enum SearchKind: String, Codable, Sendable, CaseIterable {
    case files, folders, all
}

/// The order of the results (S6). The statement sorts with it; `before` merges several roots the same way.
public enum SearchSort: String, Codable, Sendable, CaseIterable {
    case sizeDescending, sizeAscending, nameAscending, nameDescending, newest, oldest, path

    /// The order of `DiskQuery.search`: folders after files by size; text compared byte-wise like
    /// DuckDB; a missing modification time last.
    public func before(_ a: SearchRow, _ b: SearchRow) -> Bool {
        func less(_ x: String, _ y: String) -> Bool { x.utf8.lexicographicallyPrecedes(y.utf8) }
        func byTime(_ newestFirst: Bool) -> Bool {
            switch (a.mtime?.value, b.mtime?.value) {
            case let (x?, y?) where x != y: return newestFirst ? x > y : x < y
            case (nil, _?): return false
            case (_?, nil): return true
            default: return less(a.path, b.path)
            }
        }
        switch self {
        case .sizeDescending, .sizeAscending:
            if a.isDir != b.isDir { return !a.isDir }
            if a.bytes.value != b.bytes.value {
                return self == .sizeDescending ? a.bytes.value > b.bytes.value : a.bytes.value < b.bytes.value
            }
            return less(a.path, b.path)
        case .nameAscending:
            return a.sortName != b.sortName ? less(a.sortName, b.sortName) : less(a.path, b.path)
        case .nameDescending:
            return a.sortName != b.sortName ? less(b.sortName, a.sortName) : less(b.path, a.path)
        case .newest: return byTime(true)
        case .oldest: return byTime(false)
        case .path: return less(a.path, b.path)
        }
    }
}

/// What Search remembers between launches (S3, S5, S6).
public struct SearchPreferences: Codable, Sendable, Equatable {
    public var caseSensitive = false
    public var kind: SearchKind = .files
    public var sort: SearchSort = .sizeDescending

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SearchPreferences()
        caseSensitive = (try? c.decodeIfPresent(Bool.self, forKey: .caseSensitive)) ?? nil ?? d.caseSensitive
        kind = (try? c.decodeIfPresent(SearchKind.self, forKey: .kind)) ?? nil ?? d.kind
        sort = (try? c.decodeIfPresent(SearchSort.self, forKey: .sort)) ?? nil ?? d.sort
    }
}
