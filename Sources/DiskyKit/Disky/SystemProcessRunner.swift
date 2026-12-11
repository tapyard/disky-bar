import Foundation
import os

/// A value that is set once; `value` waits for it.
final class Latch<Value: Sendable>: Sendable {
    private struct State {
        var value: Value?
        var waiters: [CheckedContinuation<Value, Never>] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ value: Value) {
        let waiters = state.withLock { s -> [CheckedContinuation<Value, Never>] in
            guard s.value == nil else { return [] }
            s.value = value
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume(returning: value) }
    }

    var value: Value {
        get async {
            await withCheckedContinuation { continuation in
                let ready = state.withLock { s -> Value? in
                    if let v = s.value { return v }
                    s.waiters.append(continuation)
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        }
    }
}

/// Splits a byte stream into lines; keeps a partial last line until more bytes (or `finish`).
struct LineSplitter {
    private var buffer = Data()

    mutating func feed(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(Self.decode(buffer[buffer.startIndex..<newline]))
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        return lines.filter { !$0.isEmpty }
    }

    mutating func finish() -> String? {
        defer { buffer = Data() }
        let line = Self.decode(buffer[...])
        return line.isEmpty ? nil : line
    }

    private static func decode(_ bytes: Data.SubSequence) -> String {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        return line
    }
}

/// Reads a pipe to EOF without blocking a thread; reports complete lines as they arrive.
final class PipeReader: Sendable {
    private struct State {
        var data = Data()
        var splitter = LineSplitter()
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let finished = Latch<Data>()
    private let tailLimit: Int?
    private let onLine: (@Sendable (String) -> Void)?

    /// `tailLimit`: keep only the last N bytes (stderr: progress lines must not pile up).
    init(_ handle: FileHandle, tailLimit: Int?, onLine: (@Sendable (String) -> Void)?) {
        self.tailLimit = tailLimit
        self.onLine = onLine
        handle.readabilityHandler = { [self] h in
            let chunk = h.availableData
            if chunk.isEmpty {
                h.readabilityHandler = nil
                finish()
            } else {
                append(chunk)
            }
        }
    }

    var data: Data { get async { await finished.value } }

    private func append(_ chunk: Data) {
        let lines = state.withLock { s -> [String] in
            s.data.append(chunk)
            if let limit = tailLimit, s.data.count > limit { s.data.removeFirst(s.data.count - limit) }
            return onLine == nil ? [] : s.splitter.feed(chunk)
        }
        lines.forEach { onLine?($0) }
    }

    private func finish() {
        let (last, data) = state.withLock { s in (s.splitter.finish(), s.data) }
        if onLine != nil, let last { onLine?(last) }
        finished.set(data)
    }
}

/// The real runner: `Process` with pipes. Cancellation is SIGINT, not `terminate()`.
public struct SystemProcessRunner: DiskyProcessRunning {
    private let environment: [String: String]?

    /// `environment` entries are added to (override) the inherited environment.
    public init(environment: [String: String]? = nil) { self.environment = environment }

    public func run(_ binary: URL, _ args: [String], stderrLine: (@Sendable (String) -> Void)?,
                    cancel: CancellationSignal?) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = binary
        process.arguments = args
        if let environment {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        let stdout = Pipe(), stderr = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr

        let outReader = PipeReader(stdout.fileHandleForReading, tailLimit: nil, onLine: nil)
        let errReader = PipeReader(stderr.fileHandleForReading, tailLimit: 65_536, onLine: stderrLine)
        let exited = Latch<Int32>()
        let alive = OSAllocatedUnfairLock(initialState: true)
        process.terminationHandler = { p in
            alive.withLock { $0 = false }
            // An uncaught signal reports the signal number; make it distinguishable from an exit code.
            exited.set(p.terminationReason == .uncaughtSignal ? 128 + p.terminationStatus : p.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            throw DiskyError.launchFailed(binary, error)
        }

        let pid = process.processIdentifier
        cancel?.onCancel { [killAfter = cancel?.killAfter] in
            alive.withLock { if $0 { kill(pid, SIGINT) } }
            if let killAfter {
                DispatchQueue.global().asyncAfter(deadline: .now() + killAfter) {
                    alive.withLock { if $0 { kill(pid, SIGKILL) } }
                }
            }
        }

        let code = await exited.value
        let out = await outReader.data
        let err = await errReader.data
        return ProcessResult(stdout: out, stderr: String(decoding: err, as: UTF8.self), exitCode: code)
    }
}
