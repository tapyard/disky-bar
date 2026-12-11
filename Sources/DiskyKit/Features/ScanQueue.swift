import Foundation
import Observation

public struct ScanJob: Equatable, Sendable, Identifiable {
    public let id = UUID()
    public let diskKey: String
    public let root: URL
}

public enum ScanOutcome: Equatable, Sendable {
    case published(SnapshotFile, scanned: UInt64, bytes: UInt64)
    case cancelled
    case failed(DiskyError)
}

/// Scans one root at a time, across all disks (R3). Each scan writes a partial file that is
/// published (atomically, under a final name) only after disky reported `done`; on cancel or
/// failure the partial file is discarded.
@MainActor
@Observable
public final class ScanQueue {
    /// Failed attempts of a locked database are retried this many times (R3).
    static let lockRetries = 3

    public private(set) var running: ScanJob?
    public private(set) var progress: ScanProgress?
    public private(set) var waiting: [ScanJob] = []
    /// The last failure per root path; cleared by the root's next successful scan.
    public private(set) var failures: [String: DiskyError] = [:]

    @ObservationIgnored public var onFinished: (@MainActor (ScanJob, ScanOutcome) -> Void)?
    @ObservationIgnored var clientProvider: @MainActor () -> DiskyClient? = { nil }
    @ObservationIgnored private let store: SnapshotStore
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var current: Task<ScanOutcome, Never>?

    public init(store: SnapshotStore, clock: any WallClock, retryDelay: Duration = .seconds(2),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.store = store
        self.clock = clock
        self.retryDelay = retryDelay
        self.sleep = sleep
    }

    public func state(of root: URL) -> RootScanState {
        if running?.root == root { return .running(progress) }
        if waiting.contains(where: { $0.root == root }) { return .waiting }
        return .idle
    }

    public func isActive(_ root: URL) -> Bool { state(of: root) != .idle }
    public var isBusy: Bool { running != nil || !waiting.isEmpty }

    /// Queues the roots that are not already running or waiting.
    public func enqueue(diskKey: String, roots: [URL]) {
        for root in roots where !isActive(root) {
            waiting.append(ScanJob(diskKey: diskKey, root: root))
        }
        guard worker == nil, !waiting.isEmpty else { return }
        worker = Task { [weak self] in
            while let self, let job = self.next() {
                let outcome = await self.run(job)
                self.finish(job, outcome)
            }
            self?.worker = nil
        }
    }

    /// Stops the running scan of the root or removes it from the queue.
    public func cancel(root: URL) {
        waiting.removeAll { $0.root == root }
        if running?.root == root { current?.cancel() }
    }

    public func cancelAll() {
        waiting = []
        current?.cancel()
    }

    public func waitUntilIdle() async {
        await worker?.value
    }

    private func next() -> ScanJob? {
        guard !waiting.isEmpty else { return nil }
        let job = waiting.removeFirst()
        running = job
        progress = nil
        return job
    }

    private func finish(_ job: ScanJob, _ outcome: ScanOutcome) {
        running = nil
        progress = nil
        switch outcome {
        case .published: failures[job.root.path] = nil
        case .failed(let error): failures[job.root.path] = error
        case .cancelled: break
        }
        onFinished?(job, outcome)
    }

    private func run(_ job: ScanJob) async -> ScanOutcome {
        guard let client = clientProvider() else {
            return .failed(DiskyError(kind: .notInstalled, title: "disky is not available"))
        }
        let store = store, clock = clock, sleep = sleep, delay = retryDelay
        let task = Task { [weak self] () -> ScanOutcome in
            for attempt in 0...Self.lockRetries {
                var partial: URL?
                do {
                    let db = try store.partialSnapshotURL(root: job.root)
                    partial = db
                    let result = try await client.scan(root: job.root, db: db) { p in
                        Task { @MainActor in self?.record(p, of: job) }
                    }
                    let file = try store.publish(partial: db, root: job.root, scannedAt: clock.now())
                    return .published(file, scanned: result.scanned, bytes: result.bytes)
                } catch {
                    if let partial { try? store.discardPartial(partial) }
                    let error = error as? DiskyError
                        ?? DiskyError(kind: .generic, title: "the scan could not be saved", detail: String(describing: error))
                    if error.kind == .cancelled { return .cancelled }
                    guard error.kind == .lockHeld, attempt < Self.lockRetries else { return .failed(error) }
                    do { try await sleep(delay) } catch { return .cancelled }
                }
            }
            return .cancelled
        }
        current = task
        let outcome = await task.value
        current = nil
        return outcome
    }

    private func record(_ p: ScanProgress, of job: ScanJob) {
        if running == job { progress = p }
    }
}

public enum RootScanState: Equatable, Sendable {
    case idle, waiting
    case running(ScanProgress?)
}
