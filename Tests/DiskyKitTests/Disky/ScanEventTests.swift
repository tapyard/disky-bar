import Foundation
import Testing
@testable import DiskyKit

@Suite struct ScanEventTests {
    @Test func parsesTheThreeEvents() throws {
        let lines = try DiskyFixture.text("scan.stderr.ndjson").split(separator: "\n").map(String.init)
        #expect(lines.compactMap(ScanEvent.parse) == [
            .start,
            .progress(ScanProgress(scanned: 15, bytes: 557_003)),
            .done(ScanProgress(scanned: 15, bytes: 557_003)),
        ])
    }

    @Test func ignoresAnythingElse() {
        for line in ["", "scanning…", "[1,2]", #"{"event":"unknown"}"#, #"{"title":"x","status":5}"#, #"{"event":"progress""#,
                     #"{"event":"progress","scanned":1,"schema_version":1}"#, #"{"event":"progress","bytes":1,"schema_version":1}"#,
                     #"{"event":"progress","scanned":1,"bytes":1}"#, #"{"event":"progress","scanned":1,"bytes":1,"schema_version":2}"#,
                     #"{"event":"start"}"#, #"{"event":"done","scanned":1,"schema_version":1}"#] {
            #expect(ScanEvent.parse(line) == nil, "\(line)")
        }
    }

    @Test func lineSplitterKeepsPartialLinesAcrossReads() {
        var splitter = LineSplitter()
        #expect(splitter.feed(Data("{\"a\":1}\n{\"b\"".utf8)) == ["{\"a\":1}"])
        #expect(splitter.feed(Data(":2}\r\n\n{\"c\"".utf8)) == ["{\"b\":2}"])
        #expect(splitter.feed(Data(":3}".utf8)).isEmpty)
        #expect(splitter.finish() == "{\"c\":3}")
        #expect(splitter.finish() == nil)
    }

    @Test func lineSplitterHandlesAMultibyteCharacterSplitAcrossReads() {
        var splitter = LineSplitter()
        let bytes = Array("é\n".utf8)  // 0xC3 0xA9 0x0A
        #expect(splitter.feed(Data(bytes[0..<1])).isEmpty)
        #expect(splitter.feed(Data(bytes[1...])) == ["é"])
    }
}
