import Foundation
import os
import Testing
@testable import DiskyKit

func hit(_ path: String, _ bytes: UInt64, mtime: UInt64? = 1_700_000_000, dir: Bool = false) -> SearchRow {
    SearchRow(path: path, bytes: dir ? 0 : bytes, mtime: mtime, isDir: dir,
              sortName: (path as NSString).lastPathComponent.lowercased())
}

/// Records the debounce waits; returns at once.
final class DebounceLog: @unchecked Sendable {
    private let waits = OSAllocatedUnfairLock(initialState: [Duration]())
    var count: Int { waits.withLock { $0.count } }
    var sleep: @Sendable (Duration) async throws -> Void {
        { [waits] d in
            waits.withLock { $0.append(d) }
            try Task.checkCancellation()
        }
    }
}

@MainActor
@Suite struct SearchModelTests {
    let queries = FakeQueries()
    let sleeps = DebounceLog()
    let two = context(rootSnaps("/r/a", newest: "a1"), rootSnaps("/r/b", newest: "b1"), rootSnaps("/r/c", newest: nil))

    func model(gone: Set<String> = []) -> SearchModel {
        let q = queries
        return SearchModel(queries: { q }, exists: { !gone.contains($0) }, sleep: sleeps.sleep)
    }

    @Test func resultsOfAllScannedRootsMergeInTheChosenOrderWithThePreferencesPassedOn() async {
        queries.setSearch("a1", [hit("/r/a/big.pdf", 50), hit("/r/a/small.pdf", 5), hit("/r/a/Docs", 0, dir: true)])
        queries.setSearch("b1", [hit("/r/b/mid.pdf", 20, mtime: nil)])
        let m = model()
        m.text = "  pdf  "
        var prefs = SearchPreferences()
        prefs.kind = .all
        await m.run(two, preferences: prefs)
        #expect(m.rows.map(\.path) == ["/r/a/big.pdf", "/r/b/mid.pdf", "/r/a/small.pdf", "/r/a/Docs"])
        #expect(m.rows.map(\.size) == [50, 20, 5, nil] && m.rows.last?.isDirectory == true)
        #expect(m.rows[1].modified == nil && m.rows[0].modified == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(!m.hasMore && m.error == nil && m.notice == nil && !m.isLoading)
        #expect(queries.searchCalls == [
            SearchCall(snapshot: "a1", folder: "/r/a", excluding: [], terms: ["pdf"], caseSensitive: false, kind: .all, sort: .sizeDescending, limit: 201),
            SearchCall(snapshot: "b1", folder: "/r/b", excluding: [], terms: ["pdf"], caseSensitive: false, kind: .all, sort: .sizeDescending, limit: 201),
        ])

        prefs.sort = .nameAscending
        prefs.caseSensitive = true
        await m.run(two, preferences: prefs)
        #expect(m.rows.map(\.name) == ["big.pdf", "Docs", "mid.pdf", "small.pdf"])
        #expect(queries.searchCalls.last?.caseSensitive == true && queries.searchCalls.last?.sort == .nameAscending)
        #expect(sleeps.count == 0, "only typing waits")
    }

    @Test func twoHundredAreShownAndMoreIsSaidWhenAnyRootHadMore() async {
        queries.setSearch("a1", (0..<150).map { hit("/r/a/f\($0)", UInt64(1_000 + $0)) })
        queries.setSearch("b1", (0..<100).map { hit("/r/b/g\($0)", UInt64($0)) })
        let m = model()
        m.text = "f*"
        await m.run(two, preferences: SearchPreferences())
        #expect(m.rows.count == 200 && m.hasMore)
        #expect(m.rows.first?.path == "/r/a/f149" && m.rows.last?.path == "/r/b/g50")

        queries.setSearch("a1", (0..<201).map { hit("/r/a/f\($0)", 1) })
        queries.setSearch("b1", [])
        m.text = "g*"
        await m.run(two, preferences: SearchPreferences())
        #expect(m.rows.count == 200 && m.hasMore)

        queries.setSearch("a1", (0..<200).map { hit("/r/a/f\($0)", 1) })
        m.text = "h*"
        await m.run(two, preferences: SearchPreferences())
        #expect(m.rows.count == 200 && !m.hasMore)
    }

    @Test func noticesInsteadOfQueries() async {
        let m = model()
        for (text, notice) in [("", nil), ("   ", nil), ("a", SearchModel.Notice.typeMore), ("a/b", .slash), ("ok x/", .slash)] {
            m.text = text
            await m.run(two, preferences: SearchPreferences())
            #expect(m.notice == notice && m.rows.isEmpty, "\(text)")
        }
        #expect(queries.searchCalls.isEmpty)
        m.text = "*"
        await m.run(two, preferences: SearchPreferences())
        #expect(m.notice == nil && queries.searchCalls.count == 2, "a lone glob searches")
    }

    @Test func aScopeNarrowsToTheRootsItTouches() async {
        let m = model()
        m.text = "pdf"
        m.setScope("/r/a/Docs/", diskKey: "disk")
        #expect(m.scopePath(for: "disk") == "/r/a/Docs" && m.scopePath(for: "other") == nil)
        await m.run(two, preferences: SearchPreferences())
        #expect(queries.searchCalls.map(\.snapshot) == ["a1"] && queries.searchCalls.map(\.folder) == ["/r/a/Docs"])

        // A folder holding roots searches each of them whole.
        m.setScope("/r", diskKey: "disk")
        await m.run(two, preferences: SearchPreferences())
        #expect(queries.searchCalls.suffix(2).map(\.folder) == ["/r/a", "/r/b"])

        // Outside every scanned root (an unscanned root included): a notice, no query.
        for outside in ["/elsewhere", "/r/c/x", "/r/ab"] {
            let before = queries.searchCalls.count
            m.setScope(outside, diskKey: "disk")
            await m.run(two, preferences: SearchPreferences())
            #expect(m.notice == .scopeOutside && m.rows.isEmpty && queries.searchCalls.count == before, "\(outside)")
        }

        m.setScope(nil, diskKey: "disk")
        #expect(m.scopePath(for: "disk") == nil)
        await m.run(two, preferences: SearchPreferences())
        #expect(m.notice == nil && queries.searchCalls.suffix(2).map(\.folder) == ["/r/a", "/r/b"])
    }

    @Test func recentFoldersAreNewestFirstWithoutRepeatsAndAtMostFivePerApp() {
        let m = model()
        for path in ["/r/a/1", "/r/a/2", "/r/a/1", "/r/a/3", "/r/a/4", "/r/a/5", "/r/a/6"] { m.setScope(path, diskKey: "disk") }
        m.setScope("/x/y", diskKey: "other")
        #expect(m.recent.count == 5 && m.recent.first?.path == "/x/y")
        #expect(m.recentScopes(for: "disk").map(\.path) == ["/r/a/6", "/r/a/5", "/r/a/4", "/r/a/3"])
        #expect(m.scope?.path == "/x/y" && m.recentScopes(for: "other").isEmpty, "the current one is not repeated")
        m.setScope(nil, diskKey: "disk")
        #expect(m.scope?.path == "/x/y", "clearing on one disk keeps another disk's scope")
    }

    @Test func theSameInputAgainRunsNothingAndTypingWaitsFirst() async {
        queries.setSearch("a1", [hit("/r/a/x.pdf", 1)])
        let m = model()
        m.text = "pdf"
        await m.run(two, preferences: SearchPreferences())
        await m.run(two, preferences: SearchPreferences())
        #expect(queries.searchCalls.count == 2 && sleeps.count == 0, "the popover reopened: nothing new to ask")
        m.text = "pdfs"
        await m.run(two, preferences: SearchPreferences())
        #expect(sleeps.count == 1 && queries.searchCalls.count == 4)
        // A new scan is a new context: searched again at once.
        let rescanned = context(rootSnaps("/r/a", newest: "a2"), rootSnaps("/r/b", newest: "b1"))
        await m.run(rescanned, preferences: SearchPreferences())
        #expect(sleeps.count == 1 && queries.searchCalls.suffix(2).map(\.snapshot) == ["a2", "b1"])
    }

    @Test func aStaleRunNeverOverwritesANewerOne() async {
        queries.setSearch("a1", [hit("/r/a/old.pdf", 1)])
        queries.setSearch("a2", [hit("/r/a/new.pdf", 2)])
        let m = model()
        m.text = "pdf"
        queries.setSearchDelay(.milliseconds(300))
        let slow = Task { await m.run(context(rootSnaps("/r/a", newest: "a1")), preferences: SearchPreferences()) }
        while queries.searchCalls.isEmpty { await Task.yield() }
        queries.setSearchDelay(nil)
        await m.run(context(rootSnaps("/r/a", newest: "a2")), preferences: SearchPreferences())
        await slow.value
        #expect(m.rows.map(\.name) == ["new.pdf"] && !m.isLoading)
    }

    @Test func aCancelledRunShowsNoErrorAndRunsAgainNextTime() async {
        queries.setSearch("a1", [hit("/r/a/x.pdf", 1)])
        let one = context(rootSnaps("/r/a", newest: "a1"))
        let m = model()
        m.text = "pdf"
        queries.setSearchDelay(.seconds(5))
        let task = Task { await m.run(one, preferences: SearchPreferences()) }
        while queries.searchCalls.isEmpty { await Task.yield() }
        task.cancel()
        await task.value
        #expect(m.error == nil && !m.isLoading && m.rows.isEmpty)
        queries.setSearchDelay(nil)
        await m.run(one, preferences: SearchPreferences())
        #expect(m.rows.map(\.name) == ["x.pdf"] && queries.searchCalls.count == 2)
    }

    @Test func aFailureIsShownAndItemsGoneSinceTheScanAreMarked() async {
        queries.setSearch("a1", [hit("/r/a/here.pdf", 2), hit("/r/a/gone.pdf", 1)])
        let one = context(rootSnaps("/r/a", newest: "a1"))
        let m = model(gone: ["/r/a/gone.pdf"])
        m.text = "pdf"
        await m.run(one, preferences: SearchPreferences())
        #expect(m.rows.map(\.isGone) == [false, true])

        queries.fail(with: DiskyError(kind: .usage, title: "boom", detail: ""))
        m.text = "pdf2"
        await m.run(one, preferences: SearchPreferences())
        #expect(m.error == "boom" && m.rows.isEmpty)
    }

    @Test func withoutDiskyOrAScanNothingIsAskedAndDiskyFoundLaterSearches() async {
        queries.setSearch("a1", [hit("/r/a/x.pdf", 1)])
        let one = context(rootSnaps("/r/a", newest: "a1"))
        var available = false
        let q = queries
        let m = SearchModel(queries: { available ? q : nil }, exists: { _ in true }, sleep: sleeps.sleep)
        m.text = "pdf"
        await m.run(one, preferences: SearchPreferences())
        #expect(m.rows.isEmpty && m.error == nil)
        available = true
        await m.run(one, preferences: SearchPreferences())
        #expect(m.rows.map(\.name) == ["x.pdf"])

        await m.run(context(rootSnaps("/r/a", newest: nil)), preferences: SearchPreferences())
        #expect(m.rows.isEmpty && queries.searchCalls.count == 1)
    }

    @Test func theSearchTabIsSecond() {
        #expect(PopoverTab.allCases.prefix(2) == [.overview, .search] && PopoverTab.search.symbol == "magnifyingglass")
    }
}
