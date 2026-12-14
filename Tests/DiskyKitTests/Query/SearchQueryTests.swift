import Foundation
import Testing
@testable import DiskyKit

@Suite struct SearchTermTests {
    @Test func wordsAreSplitOnWhitespaceAndQuotesKeepSpaces() {
        #expect(SearchTerm.parse("  report   pdf ").map(\.text) == ["report", "pdf"])
        #expect(SearchTerm.parse(#""Report 2025" *.pdf"#).map(\.text) == ["Report 2025", "*.pdf"])
        #expect(SearchTerm.parse("").isEmpty && SearchTerm.parse("   ").isEmpty && SearchTerm.parse(#""""#).isEmpty)
    }

    @Test func aGlobHasAStarOrAQuestionMark() {
        #expect(SearchTerm("*.pdf").isGlob && SearchTerm("IMG_????").isGlob && !SearchTerm("report").isGlob)
    }

    @Test func searchingNeedsTwoCharactersOrAGlob() {
        #expect(!SearchTerm.isSearchable([]))
        #expect(!SearchTerm.isSearchable(SearchTerm.parse("a")))
        #expect(SearchTerm.isSearchable(SearchTerm.parse("ab")))
        #expect(SearchTerm.isSearchable(SearchTerm.parse("a b")))
        #expect(SearchTerm.isSearchable(SearchTerm.parse("*")))
        #expect(SearchTerm.isSearchable(SearchTerm.parse("я")) == false)
    }

    @Test func aSlashOrALineBreakIsNeverInAName() {
        #expect(!SearchTerm("a/b").isValid && !SearchTerm("a\nb").isValid && !SearchTerm("a\0").isValid)
        #expect(SearchTerm("it's;%_\\").isValid)
    }

    @Test func preferencesDecodeWithDefaultsForMissingOrUnknownValues() throws {
        let decoded = try JSONDecoder().decode(SearchPreferences.self, from: Data(#"{"caseSensitive":true,"sort":"bogus"}"#.utf8))
        #expect(decoded.caseSensitive && decoded.sort == .sizeDescending && decoded.kind == .files)
        var settings = AppSettings()
        settings.search.kind = .folders
        settings.search.sort = .newest
        #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings)) == settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data(#"{"search":7}"#.utf8)).search == SearchPreferences())
        #expect(AppSettings().search == SearchPreferences() && !SearchPreferences().caseSensitive)
    }
}

/// The statement alone (no disky needed).
@Suite struct SearchStatementTests {
    static let hostileTerms = ["it's", "a;b", "'\u{301} OR true --", ";\u{301}", "%\u{301}", "100%", "a_b", "back\\slash",
                               "'; DELETE FROM files --", "*'*", "?;?", "Приказ", "Cafe\u{301}"]

    @Test func everyStatementIsOneSelectWithoutSemicolonsAndClosedQuotes() throws {
        for term in Self.hostileTerms {
            for caseSensitive in [false, true] {
                for sort in SearchSort.allCases {
                    for kind in SearchKind.allCases {
                        let sql = try DiskQuery.search(under: "/a/it's;x", excluding: ["/a/m;'"], physical: caseSensitive,
                                                       terms: [SearchTerm(term), SearchTerm("x")], caseSensitive: caseSensitive,
                                                       kind: kind, sort: sort, limit: 201)
                        #expect(sql.text.hasPrefix("SELECT "))
                        #expect(!sql.text.unicodeScalars.contains(";") && !sql.text.unicodeScalars.contains("\n"), "\(sql.text)")
                        #expect(sql.text.unicodeScalars.filter { $0 == "'" }.count % 2 == 0, "\(sql.text)")
                        #expect(DiskyClient.isSingleSelect(sql.text))
                    }
                }
            }
        }
    }

    @Test func termsThatCannotBeInANameAndAnEmptySearchThrow() {
        for bad in ["a/b", "", "x\ny", "x\0", "x\ry"] {
            #expect(throws: DiskQueryError.self) {
                try DiskQuery.search(under: "/a", excluding: [], physical: true, terms: [SearchTerm(bad)],
                                     caseSensitive: false, kind: .files, sort: .path, limit: 1)
            }
        }
        #expect(throws: DiskQueryError.emptySearch) {
            try DiskQuery.search(under: "/a", excluding: [], physical: true, terms: [], caseSensitive: false, kind: .files, sort: .path, limit: 1)
        }
        #expect(throws: DiskQueryError.invalidLimit(0)) {
            try DiskQuery.search(under: "/a", excluding: [], physical: true, terms: [SearchTerm("ab")],
                                 caseSensitive: false, kind: .files, sort: .path, limit: 0)
        }
    }

    @Test func caseInsensitiveLowersBothSidesAndATermWithDifferentFormsIsMatchedInEach() throws {
        /// Byte-wise: `String.contains` treats NFC and NFD as equal.
        func has(_ text: String, _ part: String) -> Bool { Data(text.utf8).range(of: Data(part.utf8)) != nil }
        let insensitive = try DiskQuery.search(under: "/a", excluding: [], physical: true, terms: [SearchTerm("Caf\u{e9}")],
                                               caseSensitive: false, kind: .all, sort: .path, limit: 5).text
        #expect(has(insensitive, "(lower(name) LIKE lower('%Caf\u{e9}%') ESCAPE '\\' OR lower(name) LIKE lower('%Cafe\u{301}%') ESCAPE '\\')"))
        let plain = try DiskQuery.search(under: "/a", excluding: [], physical: true, terms: [SearchTerm("ab")],
                                         caseSensitive: true, kind: .files, sort: .path, limit: 5).text
        #expect(has(plain, "(name LIKE '%ab%' ESCAPE '\\')") && !has(plain, "lower(name) LIKE"))
        let glob = try DiskQuery.search(under: "/a", excluding: [], physical: true, terms: [SearchTerm("a_%?*\\")],
                                        caseSensitive: true, kind: .files, sort: .path, limit: 5).text
        #expect(has(glob, "name LIKE 'a\\_\\%_%\\\\' ESCAPE"))
    }
}

/// Builds a scanned tree with names for the search; matching runs in the real disky (DuckDB).
@Suite struct SearchIntegrationTests {
    static let nfdCafe = "Cafe\u{301}.txt"
    static let files: [String: UInt64] = [
        "Docs/Report 2025.PDF": 300, "Docs/report-draft.pdf": 200, "Docs/notes.txt": 50,
        "Docs/Приказ РКН.pdf": 120, "Docs/\(nfdCafe)": 10, "Docs/Caf\u{e9} menu.txt": 20,
        "Photos/IMG_0001.jpg": 1_000, "Photos/IMG_12.jpg": 900, "Photos/IMGX0001.jpg": 800,
        "it's/100%_sure.txt": 5, "semi;colon/a;b.txt": 6, "back\\slash/x\\y.txt": 8,
        "Reports/q1.csv": 7, "mnt/report-mounted.pdf": 40,
    ]

    struct Scan {
        let client: DiskyClient
        let snapshot: URL
        let tree: String

        /// Paths relative to the tree, in the statement's order.
        func names(_ query: String, caseSensitive: Bool = false, kind: SearchKind = .files, sort: SearchSort = .sizeDescending,
                   under: String? = nil, excluding: [String] = [], limit: Int = 100) async -> [String] {
            await rows(query, caseSensitive: caseSensitive, kind: kind, sort: sort, under: under, excluding: excluding, limit: limit)
                .map { String($0.path.dropFirst(tree.count + 1)) }
        }

        /// An error is recorded and gives `[]` (so it reads inside `#expect`).
        func rows(_ query: String, caseSensitive: Bool = false, kind: SearchKind = .files, sort: SearchSort = .sizeDescending,
                  under: String? = nil, excluding: [String] = [], limit: Int = 100) async -> [SearchRow] {
            do {
                let sql = try DiskQuery.search(under: under ?? tree, excluding: excluding, physical: false, terms: SearchTerm.parse(query),
                                               caseSensitive: caseSensitive, kind: kind, sort: sort, limit: limit)
                return try await client.query(snapshot, sql, limit: limit, as: SearchRow.self)
            } catch {
                Issue.record(error)
                return []
            }
        }
    }

    func withScan(_ body: (Scan) async throws -> Void) async throws {
        try await TestDirectory.with { dir in
            let tree = dir.appending(path: "tree"), home = dir.appending(path: "home")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            for (rel, size) in Self.files {
                // `appending(path:)` would normalize nothing, but keep the exact bytes of the NFD name.
                let path = tree.path + "/" + rel
                try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                #expect(FileManager.default.createFile(atPath: path, contents: Data(repeating: 0x61, count: Int(size))))
            }
            let client = DiskyClient(binary: DiskyIntegrationTests.installed!,
                                     runner: SystemProcessRunner(environment: ["HOME": home.path]), physical: false)
            let snapshot = dir.appending(path: "snapshot.db")
            _ = try await client.scan(root: tree, db: snapshot) { _ in }
            try await body(Scan(client: client, snapshot: snapshot, tree: tree.path))
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func caseModesSubstringsAndGlobs() async throws {
        try await withScan { s in
            let mnt = s.tree + "/mnt"
            #expect(await s.names("report") == ["Docs/Report 2025.PDF", "Docs/report-draft.pdf", "mnt/report-mounted.pdf"])
            #expect(await s.names("report", excluding: [mnt]) == ["Docs/Report 2025.PDF", "Docs/report-draft.pdf"])
            #expect(await s.names("report", caseSensitive: true) == ["Docs/report-draft.pdf", "mnt/report-mounted.pdf"])
            #expect(await s.names("REPORT", caseSensitive: true).isEmpty)

            #expect(await s.names("*.pdf", excluding: [mnt]) == ["Docs/Report 2025.PDF", "Docs/report-draft.pdf", "Docs/Приказ РКН.pdf"])
            #expect(await s.names("*.pdf", caseSensitive: true, excluding: [mnt]) == ["Docs/report-draft.pdf", "Docs/Приказ РКН.pdf"])
            #expect(await s.names("*.pdf report", excluding: [mnt]) == ["Docs/Report 2025.PDF", "Docs/report-draft.pdf"])
            #expect(await s.names(#""Report 2025""#) == ["Docs/Report 2025.PDF"])
            // A glob covers the whole name: `report*` is not `draft-report…`, `*.pd` is not `.pdf`.
            #expect(await s.names("*.pd").isEmpty)

            // Unicode case folding, both directions.
            #expect(await s.names("ПРИКАЗ") == ["Docs/Приказ РКН.pdf"])
            #expect(await s.names("приказ") == ["Docs/Приказ РКН.pdf"])
            #expect(await s.names("приказ", caseSensitive: true).isEmpty)
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func composedAndDecomposedNamesAreBothFound() async throws {
        try await withScan { s in
            let expected = Set(["Docs/Caf\u{e9} menu.txt", "Docs/" + Self.nfdCafe])
            for query in ["caf\u{e9}", "cafe\u{301}", "CAF\u{c9}"] {
                let found = await s.names(query)
                #expect(Set(found.map { $0.precomposedStringWithCanonicalMapping }) == Set(expected.map { $0.precomposedStringWithCanonicalMapping }),
                        "\(query.unicodeScalars.map { String($0.value, radix: 16) })")
                #expect(found.count == 2)
            }
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func wildcardsOfSQLAreLiteralAndGlobsWorkPerCharacter() async throws {
        try await withScan { s in
            #expect(await s.names("IMG_0001") == ["Photos/IMG_0001.jpg"], "`_` is not a wildcard")
            #expect(await s.names("IMG_????.jpg") == ["Photos/IMG_0001.jpg"])
            #expect(await s.names("IMG?0001.jpg") == ["Photos/IMG_0001.jpg", "Photos/IMGX0001.jpg"])
            #expect(await s.names("IMG*.jpg").count == 3)
            #expect(await s.names("100%_sure") == ["it's/100%_sure.txt"])
            #expect(await s.names("100%") == ["it's/100%_sure.txt"])
            #expect(await s.names("0%_s*") .isEmpty, "a glob is the whole name")
            #expect(await s.names("a;b") == ["semi;colon/a;b.txt"])
            #expect(await s.names("x\\y") == ["back\\slash/x\\y.txt"])
            #expect(await s.names("it's", kind: .folders) == ["it's"])
            #expect(await s.names("'; DELETE FROM files --").isEmpty)
            #expect(await s.names("*").count == Self.files.count, "nothing was deleted")
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func kindScopeAndLimit() async throws {
        try await withScan { s in
            #expect(await s.names("report", kind: .folders) == ["Reports"])
            let all = await s.rows("report", kind: .all, excluding: [s.tree + "/mnt"])
            #expect(all.map { String($0.path.dropFirst(s.tree.count + 1)) } == ["Docs/Report 2025.PDF", "Docs/report-draft.pdf", "Reports"])
            #expect(all.map(\.isDir) == [false, false, true] && all.last?.bytes.value == 0)
            #expect(all.first?.mtime != nil && all.first?.sortName == "report 2025.pdf")
            #expect(await s.names("report", sort: .sizeAscending, under: s.tree + "/Docs") == ["Docs/report-draft.pdf", "Docs/Report 2025.PDF"])
            #expect(await s.names("*.jpg", limit: 2) == ["Photos/IMG_0001.jpg", "Photos/IMG_12.jpg"])
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func theStatementSortsLikeTheSwiftComparatorForEveryOrder() async throws {
        try await withScan { s in
            for sort in SearchSort.allCases {
                let rows = await s.rows("*", kind: .all, sort: sort)
                #expect(rows.count == Self.files.count + Set(Self.files.keys.map { ($0 as NSString).deletingLastPathComponent }).count + 1)
                #expect(rows.map(\.path) == rows.sorted(by: sort.before).map(\.path), "\(sort)")
            }
            let byName = await s.names("*.txt", sort: .nameAscending)
            #expect(byName.first?.hasSuffix("100%_sure.txt") == true)
        }
    }
}
