import Foundation
import os

/// Asks a running process to stop: SIGINT (disky treats it as "cancel", exit 5 with a partial
/// DB), then SIGKILL after `killAfter` seconds if it is still alive.
public final class CancellationSignal: Sendable {
    private struct State {
        var cancelled = false
        var handlers: [@Sendable () -> Void] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    public let killAfter: TimeInterval?

    public init(killAfter: TimeInterval? = nil) { self.killAfter = killAfter }

    public var isCancelled: Bool { state.withLock { $0.cancelled } }

    public func cancel() {
        let handlers = state.withLock { s -> [@Sendable () -> Void] in
            guard !s.cancelled else { return [] }
            s.cancelled = true
            defer { s.handlers = [] }
            return s.handlers
        }
        handlers.forEach { $0() }
    }

    /// Runs `handler` on `cancel()`, at once when already cancelled.
    public func onCancel(_ handler: @escaping @Sendable () -> Void) {
        let runNow = state.withLock { s -> Bool in
            if s.cancelled { return true }
            s.handlers.append(handler)
            return false
        }
        if runNow { handler() }
    }
}

public struct ProcessResult: Sendable, Equatable {
    public let stdout: Data
    /// The tail (last 64 KB) of stderr, decoded leniently.
    public let stderr: String
    public let exitCode: Int32

    public init(stdout: Data, stderr: String, exitCode: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

public protocol DiskyProcessRunning: Sendable {
    /// Runs `binary` with `args` and returns once it exited, whatever the exit code. Throws only
    /// when the process cannot be started (`DiskyError` kind `.launchFailed`).
    /// `stderrLine` receives every complete stderr line while the process runs.
    func run(_ binary: URL, _ args: [String], stderrLine: (@Sendable (String) -> Void)?,
             cancel: CancellationSignal?) async throws -> ProcessResult
}
