import Foundation
import os
import Testing
@testable import DiskyKit

/// The real `Process` runner against /bin/sh.
@Suite struct SystemProcessRunnerTests {
    let sh = URL(fileURLWithPath: "/bin/sh")

    @Test func collectsStdoutStderrAndTheExitCode() async throws {
        let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
        let result = try await SystemProcessRunner().run(sh, ["-c", "printf out; printf 'a\\nb\\nc' >&2; exit 3"],
                                                         stderrLine: { line in lines.withLock { $0.append(line) } }, cancel: nil)
        #expect(String(decoding: result.stdout, as: UTF8.self) == "out")
        #expect(result.stderr == "a\nb\nc")
        #expect(result.exitCode == 3)
        #expect(lines.withLock { $0 } == ["a", "b", "c"])  // the unterminated last line is delivered at EOF
    }

    @Test func largeOutputDoesNotDeadlock() async throws {
        let result = try await SystemProcessRunner().run(sh, ["-c", "head -c 3000000 /dev/zero; head -c 300000 /dev/zero >&2"],
                                                         stderrLine: nil, cancel: nil)
        #expect(result.stdout.count == 3_000_000)
        #expect(result.stderr.utf8.count == 65_536)  // only the tail of stderr is kept
    }

    @Test func environmentIsAddedToTheInherited() async throws {
        let result = try await SystemProcessRunner(environment: ["DISKYBAR_TEST": "x y"])
            .run(sh, ["-c", "printf '%s|%s' \"$DISKYBAR_TEST\" \"$PATH\""], stderrLine: nil, cancel: nil)
        let out = String(decoding: result.stdout, as: UTF8.self)
        #expect(out.hasPrefix("x y|/"))
    }

    @Test func aMissingBinaryIsLaunchFailed() async {
        let error = await #expect(throws: DiskyError.self) {
            try await SystemProcessRunner().run(URL(fileURLWithPath: "/nonexistent/disky"), [], stderrLine: nil, cancel: nil)
        }
        guard case .launchFailed? = error?.kind else { Issue.record("expected .launchFailed, got \(String(describing: error))"); return }
    }

    @Test func cancelSendsSIGINT() async throws {
        let signal = CancellationSignal()
        let start = Date()
        let task = Task { try await SystemProcessRunner().run(URL(fileURLWithPath: "/bin/sleep"), ["30"], stderrLine: nil, cancel: signal) }
        try await Task.sleep(for: .milliseconds(300))
        signal.cancel()
        let result = try await task.value
        #expect(result.exitCode == 128 + SIGINT)
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func cancelBeforeLaunchStillStopsTheProcess() async throws {
        let signal = CancellationSignal()
        signal.cancel()
        let result = try await SystemProcessRunner().run(URL(fileURLWithPath: "/bin/sleep"), ["30"], stderrLine: nil, cancel: signal)
        #expect(result.exitCode == 128 + SIGINT)
    }

    @Test func killAfterEscalatesWhenSIGINTIsIgnored() async throws {
        let signal = CancellationSignal(killAfter: 0.5)
        let task = Task { try await SystemProcessRunner().run(sh, ["-c", "trap '' INT; exec sleep 30"], stderrLine: nil, cancel: signal) }
        try await Task.sleep(for: .milliseconds(300))
        signal.cancel()
        let result = try await task.value
        #expect(result.exitCode == 128 + SIGKILL)
    }
}
