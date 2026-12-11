import Foundation
import Testing
@testable import DiskyKit

@Suite struct ErrorMappingTests {
    @Test(arguments: [
        (Int32(1), DiskyErrorKind.generic, false), (2, .usage, false), (3, .io, true),
        (4, .notFound, false), (5, .partialScan, false), (6, .lockHeld, true), (99, .generic, false),
    ])
    func exitCodesMapToKinds(code: Int32, kind: DiskyErrorKind, retryable: Bool) {
        let error = DiskyError.fromExit(code, stderr: "boom\n")
        #expect(error.kind == kind)
        #expect(error.retryable == retryable)
        #expect(error.exitCode == code)
        #expect(error.title == "disky exited with code \(code)")
        #expect(error.detail == "boom")
    }

    @Test func rfc9457BodyProvidesTitleAndDetail() throws {
        let error = DiskyError.fromExit(3, stderr: try DiskyFixture.text("error_io.stderr.json"))
        #expect(error.kind == .io)
        #expect(error.title == "i/o error")
        #expect(error.detail.hasPrefix("IO Error: Cannot open file"))
        #expect(error.retryable)
    }

    @Test func theProblemIsTheLastDocumentAfterScanEvents() throws {
        let error = DiskyError.fromExit(5, stderr: try DiskyFixture.text("scan_cancelled.stderr.ndjson"))
        #expect(error.kind == .partialScan)
        #expect(error.title == "scan cancelled")
        #expect(error.detail.hasPrefix("interrupted at 15174 entries"))
        #expect(!error.retryable)
    }

    @Test func lockHeldWithTheServersOwnRetryableFlag() {
        let body = #"{"detail":"another disky holds the lock","retryable":true,"status":6,"title":"lock held","type":"https://disky.dev/errors/lock-held","schema_version":1}"#
        let error = DiskyError.fromExit(6, stderr: body + "\n")
        #expect(error.kind == .lockHeld && error.retryable && error.title == "lock held")
    }

    @Test func plainTextStderrIsKeptAsDetail() {
        let error = DiskyError.fromExit(1, stderr: "line one\nthe last line\n")
        #expect(error.detail == "the last line")
    }
}
