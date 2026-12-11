import Darwin
import Foundation
import Testing
@testable import DiskyKit

/// The statements alone (no disky needed).
@Suite struct DiskQueryStatementTests {
    static let hostile = ["/a/it's", "/a/100%", "/a/a_b", "/a/semi;colon", "/a/dash--dash", "/a/back\\slash",
                          "/a/'\u{301} OR true --", "/a/;\u{301}", "/a/%\u{301}",
                          "/a/'; DELETE FROM files --", "/", "/a/b/"]

    static func all(_ path: String, _ excluding: [String]) throws -> [SafeSQL] {
        [try DiskQuery.children(of: path, excluding: excluding, physical: true, limit: 10),
         try DiskQuery.topFiles(under: path, excluding: excluding, physical: false, limit: 10),
         try DiskQuery.extensions(under: path, excluding: excluding, physical: true, limit: 10),
         try DiskQuery.totals(under: path, excluding: excluding, physical: false)]
    }

    @Test func everyStatementIsOneSelectWithoutSemicolons() throws {
        for path in Self.hostile {
            for sql in try Self.all(path, Self.hostile) {
                #expect(sql.text.hasPrefix("SELECT "))
                #expect(!sql.text.contains(";"), "\(sql.text)")
                #expect(!sql.text.unicodeScalars.contains(";") && !sql.text.unicodeScalars.contains("\n"))
                // Every literal is closed: quotes come in pairs.
                #expect(sql.text.unicodeScalars.filter { $0 == "'" }.count % 2 == 0, "\(sql.text)")
            }
        }
    }

    @Test(arguments: ["/a/new\nline", "/a/cr\rx", "/a/nul\0x", "relative/path", "", "~/x"])
    func unsafeOrRelativePathsThrow(_ path: String) {
        #expect(throws: DiskQueryError.self) { try Self.all(path, []) }
        for builder in [{ try DiskQuery.totals(under: "/a", excluding: [path], physical: true) },
                        { try DiskQuery.children(of: "/a", excluding: [path], physical: true, limit: 1) }] {
            #expect(throws: DiskQueryError.self) { try builder() }
        }
    }

    @Test func aLimitMustBePositive() {
        #expect(throws: DiskQueryError.invalidLimit(0)) { try DiskQuery.topFiles(under: "/a", excluding: [], physical: true, limit: 0) }
    }

    @Test func trailingSlashesAreIgnored() throws {
        let slashed = try DiskQuery.children(of: "/a/b//", excluding: ["/m/"], physical: true, limit: 5)
        #expect(try slashed == DiskQuery.children(of: "/a/b", excluding: ["/m"], physical: true, limit: 5))
    }
}

/// Every template against a real snapshot of a generated tree (installed disky, scratch HOME).
@Suite struct DiskQueryIntegrationTests {
    /// Relative path → logical size. Names that would break naive SQL; "new\nline" can only be listed.
    static let files: [String: UInt64] = [
        "big.bin": 100_000, "noext": 333, "a/x.txt": 10_000, "a/sub/y.txt": 5_000,
        "mnt/z.bin": 40_000, "mnt/deep/w.bin": 1_000, "mnt-other/k.bin": 7_000,
        "a_b/f.dat": 11, "aXb/f.dat": 22, "p%q/f.dat": 33, "pZZq/f.dat": 44, "it's/f.dat": 55,
        "semi;colon/f.dat": 66, "dash--dash/f.dat": 77, "back\\slash/f.dat": 88, "new\nline/f.dat": 99,
        // A combining mark after `'`, `%`, `;` makes one `Character` but stays a separate scalar.
        "q'\u{301}x/f.dat": 111, "c%\u{301}d/f.dat": 122, "cZZ\u{301}d/f.dat": 133, "s;\u{301}t/f.dat": 144,
    ]

    struct Scan {
        let client: DiskyClient
        let snapshot: URL
        let tree: String
        let physical: [String: UInt64]   // relative path → st_blocks * 512

        func rows<Row: Decodable & Sendable>(_ sql: SafeSQL, _ type: Row.Type) async throws -> [Row] {
            try await client.query(snapshot, sql, limit: 1000, as: type)
        }
        /// `[bytes, files]`; an error is recorded and gives `[]` (so it reads inside `#expect`).
        func totals(_ under: String, excluding: [String] = [], physical: Bool = false) async -> [UInt64] {
            do {
                let rows = try await rows(DiskQuery.totals(under: under, excluding: excluding, physical: physical), TotalsRow.self)
                #expect(rows.count == 1)
                return rows.flatMap { [$0.bytes.value, $0.files.value] }
            } catch {
                Issue.record(error)
                return []
            }
        }
        /// The reference: the generated files under `folder` minus those under `excluding`.
        func expected(_ folder: String, excluding: [String] = [], physical usePhysical: Bool = false) -> [UInt64] {
            func isUnder(_ path: String, _ f: String) -> Bool { path == f || path.hasPrefix(f == "/" ? "/" : f + "/") }
            let hits = DiskQueryIntegrationTests.files.filter { rel, _ in
                let path = tree + "/" + rel
                return isUnder(path, folder) && !excluding.contains { isUnder(path, $0) }
            }
            return [hits.keys.reduce(0) { $0 + (usePhysical ? physical[$1]! : DiskQueryIntegrationTests.files[$1]!) }, UInt64(hits.count)]
        }
    }

    func withScan(_ body: (Scan) async throws -> Void) async throws {
        try await TestDirectory.with { dir in
            let tree = dir.appending(path: "tree"), home = dir.appending(path: "home")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: tree.appending(path: "empty"), withIntermediateDirectories: true)
            var physical: [String: UInt64] = [:]
            for (rel, size) in Self.files {
                let url = tree.appending(path: rel)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(repeating: 0x61, count: Int(size)).write(to: url)
                var info = stat()
                #expect(lstat(url.path, &info) == 0)
                physical[rel] = UInt64(info.st_blocks) * 512
            }
            let client = DiskyClient(binary: DiskyIntegrationTests.installed!,
                                     runner: SystemProcessRunner(environment: ["HOME": home.path]), physical: false)
            let snapshot = dir.appending(path: "snapshot.db")
            _ = try await client.scan(root: tree, db: snapshot) { _ in }
            try await body(Scan(client: client, snapshot: snapshot, tree: tree.path, physical: physical))
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func totalsWithAndWithoutExclusions() async throws {
        try await withScan { s in
            let t = s.tree
            #expect(await s.totals(t) == s.expected(t))
            #expect(await s.totals(t)[1] == UInt64(Self.files.count))
            #expect(await s.totals(t, physical: true) == s.expected(t, physical: true))
            #expect(s.expected(t, physical: true)[0] != s.expected(t)[0], "physical and logical differ for this tree")

            // A mount point: the exact row and its descendants go, a sibling sharing the prefix stays.
            let mnt = t + "/mnt"
            #expect(await s.totals(t, excluding: [mnt]) == s.expected(t, excluding: [mnt]))
            #expect(await s.totals(t, excluding: [mnt])[0] == s.expected(t)[0] - 41_000)
            #expect(await s.totals(t + "/mnt-other", excluding: [mnt]) == [7_000, 1])

            // Empty, excluded-only and missing folders give 0, not NULL.
            #expect(await s.totals(t + "/empty") == [0, 0])
            #expect(await s.totals(mnt, excluding: [mnt]) == [0, 0])
            #expect(await s.totals(mnt + "/deep", excluding: [mnt]) == [0, 0])
            #expect(await s.totals(t + "/nothing-here") == [0, 0])

            // `/` as the root: everything of the snapshot.
            #expect(await s.totals("/") == s.expected(t))
            #expect(await s.totals("/", excluding: [t]) == [0, 0])
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func hostileNamesMatchOnlyThemselves() async throws {
        try await withScan { s in
            let t = s.tree
            for (name, size) in [("a_b", 11), ("aXb", 22), ("p%q", 33), ("pZZq", 44), ("it's", 55),
                                 ("semi;colon", 66), ("dash--dash", 77), ("back\\slash", 88),
                                 ("q'\u{301}x", 111), ("c%\u{301}d", 122), ("cZZ\u{301}d", 133), ("s;\u{301}t", 144)] as [(String, UInt64)] {
                #expect(await s.totals(t + "/" + name) == [size, 1], "\(name)")
                #expect(await s.totals(t, excluding: [t + "/" + name]) == s.expected(t, excluding: [t + "/" + name]), "\(name)")
                let children = try await s.rows(DiskQuery.children(of: t + "/" + name, excluding: [], physical: false, limit: 10), FolderChildRow.self)
                #expect(children.map(\.path) == [t + "/" + name + "/f.dat"], "\(name)")
                #expect(children.map(\.bytes.value) == [size])
            }
            // `_` and `%` are not wildcards: excluding `a_b` keeps `aXb`, excluding `p%q` keeps `pZZq`.
            #expect(await s.totals(t + "/aXb", excluding: [t + "/a_b"]) == [22, 1])
            #expect(await s.totals(t + "/pZZq", excluding: [t + "/p%q"]) == [44, 1])

            // A newline in a name is listed but can never be embedded in a statement.
            #expect(throws: DiskQueryError.unsafePath(t + "/new\nline")) {
                try DiskQuery.children(of: t + "/new\nline", excluding: [], physical: true, limit: 10)
            }
            let all = try await s.rows(DiskQuery.children(of: t, excluding: [], physical: false, limit: 100), FolderChildRow.self)
            #expect(all.first { $0.path == t + "/new\nline" }?.bytes.value == 99)
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func childrenAreCumulativeAndLargestFirst() async throws {
        try await withScan { s in
            let t = s.tree, mnt = t + "/mnt"
            for (excluding, physical) in [([String](), false), ([mnt], false), ([mnt], true)] {
                let rows = try await s.rows(DiskQuery.children(of: t, excluding: excluding, physical: physical, limit: 100), FolderChildRow.self)
                let topLevel = Set(Self.files.keys.map { String($0.split(separator: "/", maxSplits: 1)[0]) } + ["empty"])
                    .map { t + "/" + $0 }.filter { !excluding.contains($0) }
                #expect(Set(rows.map(\.path)) == Set(topLevel))
                for row in rows {
                    #expect([row.bytes.value, row.files.value] == s.expected(row.path, excluding: excluding, physical: physical), "\(row.path)")
                    #expect(row.isDirectory == !["big.bin", "noext"].contains(URL(fileURLWithPath: row.path).lastPathComponent))
                }
                #expect(rows.map(\.bytes.value) == rows.map(\.bytes.value).sorted(by: >))
            }
            let a = try await s.rows(DiskQuery.children(of: t + "/a/", excluding: [], physical: false, limit: 10), FolderChildRow.self)
            #expect(a.map(\.path) == [t + "/a/x.txt", t + "/a/sub"] && a.map(\.bytes.value) == [10_000, 5_000])
            let empty = try await s.rows(DiskQuery.children(of: t + "/empty", excluding: [], physical: false, limit: 10), FolderChildRow.self)
            #expect(empty.isEmpty)
            let limited = try await s.rows(DiskQuery.children(of: t, excluding: [], physical: false, limit: 2), FolderChildRow.self)
            #expect(limited.map(\.path) == [t + "/big.bin", t + "/mnt"])

            // `/` as the folder: one child, the first component of the tree's path, holding everything.
            let root = try await s.rows(DiskQuery.children(of: "/", excluding: [], physical: false, limit: 10), FolderChildRow.self)
            #expect(root.map(\.path) == ["/" + t.split(separator: "/")[0]])
            #expect(root.map(\.bytes.value) == [s.expected(t)[0]] && root.allSatisfy(\.isDirectory))
        }
    }

    @Test(.enabled(if: DiskyIntegrationTests.diskyInstalled, DiskyIntegrationTests.skipNote))
    func topFilesAndExtensions() async throws {
        try await withScan { s in
            let t = s.tree, mnt = t + "/mnt"
            let top = try await s.rows(DiskQuery.topFiles(under: t, excluding: [mnt], physical: false, limit: 3), TopFileRow.self)
            #expect(top.map(\.path) == [t + "/big.bin", t + "/a/x.txt", t + "/mnt-other/k.bin"])
            #expect(top.map(\.size.value) == [100_000, 10_000, 7_000])
            #expect(top.allSatisfy { $0.mtime.map { abs(Double($0.value) - Date().timeIntervalSince1970) < 3600 } ?? false })
            let physicalTop = try await s.rows(DiskQuery.topFiles(under: t, excluding: [], physical: true, limit: 1), TopFileRow.self)
            #expect(physicalTop.map(\.size.value) == [s.physical["big.bin"]!])

            let ext = try await s.rows(DiskQuery.extensions(under: t, excluding: [mnt], physical: false, limit: 20), ExtensionRow.self)
            let byExt = Dictionary(uniqueKeysWithValues: ext.map { ($0.ext, [$0.files.value, $0.bytes.value]) })
            #expect(byExt["bin"] == [2, 107_000])
            #expect(byExt["dat"] == [13, 1_005])
            #expect(byExt[DiskQuery.noExtension] == [1, 333])
            #expect(byExt["txt"] == [2, 15_000])
            #expect(ext.map(\.bytes.value) == ext.map(\.bytes.value).sorted(by: >))
            let physicalExt = try await s.rows(DiskQuery.extensions(under: t + "/a", excluding: [], physical: true, limit: 20), ExtensionRow.self)
            #expect(physicalExt.map(\.bytes.value) == [s.physical["a/x.txt"]! + s.physical["a/sub/y.txt"]!])
        }
    }
}
