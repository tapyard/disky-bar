import Foundation
import Testing
@testable import DiskyKit

/// Models against the JSON of the real disky 0.11.0.
@Suite struct ModelDecodingTests {
    @Test func statsRecord() throws {
        let stats = try DiskyClient.decodeRecord(Stats.self, from: DiskyFixture.data("stats.json"))
        #expect(stats.totalBytes == 557_003)
        #expect(stats.files == 6)
        #expect(stats.dirs == 9)
        #expect(stats.avgBytes == 92_833)
        #expect(stats.largestBytes == 300_000)
        #expect(!stats.partial)
        #expect(stats.scanDurationS == 0)
        #expect(stats.scanRoot == "__ROOT__")
        #expect(stats.scannedAt == Date(timeIntervalSince1970: 1_797_019_452))  // 2026-12-11T20:04:12Z
    }

    @Test func statsWithoutOptionalFields() throws {
        let json = #"{"schema_version":1,"record":{"total_bytes":1,"files":0,"dirs":0,"avg_bytes":0,"largest_bytes":0,"partial":true}}"#
        let stats = try DiskyClient.decodeRecord(Stats.self, from: Data(json.utf8))
        #expect(stats.partial)
        #expect(stats.scannedAt == nil && stats.scanRoot == nil && stats.scanDurationS == nil)
    }

    @Test func dirsTopExt() throws {
        let dirs = try DiskyClient.decodeEnvelope([DirRow].self, from: DiskyFixture.data("dirs.json"))
        #expect(dirs.count == 4)
        #expect(dirs[0].path == "__ROOT__/proj/node_modules/pkg" && dirs[0].totalSize == 300_000)

        let top = try DiskyClient.decodeEnvelope([FileRow].self, from: DiskyFixture.data("top.json"))
        #expect(top.map(\.size) == [300_000, 120_000, 80_000, 50_000, 7_000])
        #expect(top[0].ext == "bin")
        #expect(top[0].mtime == Date(timeIntervalSince1970: 1_797_019_442))
        #expect(top[4].path == "__ROOT__/docs/it's (odd) 100%_name.txt")

        let ext = try DiskyClient.decodeEnvelope([ExtRow].self, from: DiskyFixture.data("ext.json"))
        #expect(ext.last == ExtRow(ext: "txt", files: 2, totalSize: 7_003))
    }

    @Test func cleanupDryRun() throws {
        let report = try DiskyClient.decode(CleanupReport.self, from: DiskyFixture.data("cleanup.json"))
        #expect(!report.applied)
        #expect(report.totalBytes == 420_000)
        #expect(report.records == [
            CleanupHit(path: "__ROOT__/proj/node_modules", category: "node_modules", bytes: 300_000, files: 1),
            CleanupHit(path: "__ROOT__/rust/target", category: "target", bytes: 120_000, files: 1),
        ])
        #expect(report.summary.map(\.category) == ["node_modules", "target"])
        #expect(report.summary[0].paths == 1)
    }

    @Test func aDateWithFractionalSeconds() throws {
        let json = #"{"path":"/a","size":1,"mtime":"2026-12-11T20:04:02.250Z"}"#
        let row = try JSONDecoder().decode(FileRow.self, from: Data(json.utf8))
        #expect(row.mtime == Date(timeIntervalSince1970: 1_797_019_442.25))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(FileRow.self, from: Data(#"{"path":"/a","size":1,"mtime":"yesterday"}"#.utf8))
        }
    }

    @Test func flexUInt64AcceptsNumbersAndNumericStrings() throws {
        struct Row: Decodable, Equatable { let bytes: FlexUInt64; let files: FlexUInt64 }
        let rows = try DiskyClient.decodeEnvelope([Row].self, from: DiskyFixture.data("query_sum.json"))
        #expect(rows.count == 1)
        #expect(rows[0].bytes.value == 557_003)  // SUM → "557003"
        #expect(rows[0].files.value == 6)        // COUNT → 6
        let big = try JSONDecoder().decode([FlexUInt64].self, from: Data(#"["18446744073709551615", 0]"#.utf8))
        #expect(big.map(\.value) == [UInt64.max, 0])
        for bad in [#"["-1"]"#, #"["12x"]"#, "[1.5]", "[null]", "[true]"] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode([FlexUInt64].self, from: Data(bad.utf8)) }
        }
    }

    @Test func aNewerSchemaVersionIsADecodeError() {
        let json = Data(#"{"kind":"dirs","schema_version":2,"records":[]}"#.utf8)
        #expect(throws: DiskyError.self) { try DiskyClient.decodeEnvelope([DirRow].self, from: json) }
        let error = try? #require(throws: DiskyError.self) { try DiskyClient.decodeEnvelope([DirRow].self, from: json) }
        #expect(error?.kind == .decode("unsupported schema_version 2"))
    }

    @Test func aMalformedRecordIsADecodeError() {
        let json = Data(#"{"kind":"dirs","schema_version":1,"records":[{"path":"/a"}]}"#.utf8)
        let error = try? #require(throws: DiskyError.self) { try DiskyClient.decodeEnvelope([DirRow].self, from: json) }
        guard case .decode? = error?.kind else { Issue.record("expected .decode, got \(String(describing: error))"); return }
    }

    @Test(arguments: [
        (#"{"kind":"dirs","records":[]}"#, "missing"),
        (#"{"kind":"dirs","schema_version":null,"records":[]}"#, "null"),
        (#"{"kind":"dirs","schema_version":"1","records":[]}"#, "a string"),
        (#"{"kind":"dirs","schema_version":true,"records":[]}"#, "a bool"),
        (#"{"kind":"dirs","schema_version":[1],"records":[]}"#, "an array"),
        (#"{"kind":"dirs","schema_version":0,"records":[]}"#, "zero"),
        (#"{"kind":"dirs","schema_version":2,"records":[]}"#, "two"),
        (#"{"kind":"dirs","schema_version":1.5,"records":[]}"#, "a fraction"),
        (#"[{"schema_version":1}]"#, "not an object"),
    ])
    func everyDocumentNeedsSchemaVersionOne(json: String, why: String) {
        let error = try? #require(throws: DiskyError.self) { try DiskyClient.decodeEnvelope([DirRow].self, from: Data(json.utf8)) }
        guard case .decode? = error?.kind else { Issue.record("\(why): expected .decode, got \(String(describing: error))"); return }
        #expect(throws: DiskyError.self) { try DiskyClient.decode(CleanupReport.self, from: Data(json.utf8)) }
        #expect(throws: DiskyError.self) { try DiskyClient.decodeRecord(Stats.self, from: Data(json.utf8)) }
    }

    @Test func schemaVersionOneIsAccepted() throws {
        let rows = try DiskyClient.decodeEnvelope([DirRow].self, from: Data(#"{"kind":"dirs","schema_version":1,"records":[]}"#.utf8))
        #expect(rows.isEmpty)
    }
}
