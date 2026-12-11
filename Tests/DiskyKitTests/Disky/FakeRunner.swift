import Foundation
import os
@testable import DiskyKit

/// A scripted `DiskyProcessRunning`: `handler` answers each call; every call is recorded.
final class FakeRunner: DiskyProcessRunning {
    typealias Handler = @Sendable (URL, [String], CancellationSignal?) async throws -> ProcessResult
    struct Call: Equatable { let binary: String; let args: [String] }

    private let handler: Handler
    private let recorded = OSAllocatedUnfairLock<[Call]>(initialState: [])
    /// Emitted to `stderrLine` before the handler answers (a running scan).
    private let stderrLines: [String]

    init(stderrLines: [String] = [], _ handler: @escaping Handler) {
        self.stderrLines = stderrLines
        self.handler = handler
    }

    convenience init(stdout: Data = Data(), stderr: String = "", exit: Int32 = 0, stderrLines: [String] = []) {
        self.init(stderrLines: stderrLines) { _, _, _ in ProcessResult(stdout: stdout, stderr: stderr, exitCode: exit) }
    }

    var calls: [Call] { recorded.withLock { $0 } }

    func run(_ binary: URL, _ args: [String], stderrLine: (@Sendable (String) -> Void)?,
             cancel: CancellationSignal?) async throws -> ProcessResult {
        recorded.withLock { $0.append(Call(binary: binary.path, args: args)) }
        stderrLines.forEach { stderrLine?($0) }
        return try await handler(binary, args, cancel)
    }
}

extension DiskyBinary {
    static let test = DiskyBinary(url: URL(fileURLWithPath: "/usr/local/bin/disky"), version: "0.11.0")
}

extension DiskyClient {
    static func fake(_ runner: FakeRunner, physical: Bool = true) -> DiskyClient {
        DiskyClient(binary: .test, runner: runner, physical: physical)
    }
}
