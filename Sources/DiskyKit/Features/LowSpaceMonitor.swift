import Foundation

/// Low-space levels per disk (R8) with hysteresis: a level is left only when the free space is
/// 1 percentage point **and** 1 GB above the threshold that entered it.
public struct LowSpaceMonitor: Sendable {
    public struct Change: Equatable, Sendable {
        public let level: LowSpaceLevel
        public let previous: LowSpaceLevel
        /// Crossing into a worse level: the only change that notifies.
        public var isWorse: Bool { level > previous }
    }

    static let percentMargin = 1.0
    static let bytesMargin: UInt64 = 1_000_000_000

    private var levels: [String: LowSpaceLevel] = [:]

    public init() {}

    /// Starts from the levels of the last run, so a disk that was already low is not announced again.
    public init(levels: [String: LowSpaceLevel]) { self.levels = levels }

    /// The remembered levels (the model saves them).
    public var remembered: [String: LowSpaceLevel] { levels }

    public func level(for key: String) -> LowSpaceLevel { levels[key] ?? .ok }

    /// Forgets disks that are no longer watched (not those only disconnected: they come back with
    /// their level), so a disk watched again starts from `.ok`.
    public mutating func keep(only keys: Set<String>) {
        levels = levels.filter { keys.contains($0.key) }
    }

    /// The new level, or nil when it did not change.
    public mutating func update(key: String, total: UInt64, available: UInt64,
                                thresholds t: LowSpaceThresholds) -> Change? {
        let previous = level(for: key)
        let next = Self.evaluate(previous: previous, total: total, available: available, thresholds: t)
        levels[key] = next
        return next == previous ? nil : Change(level: next, previous: previous)
    }

    static func evaluate(previous: LowSpaceLevel, total: UInt64, available: UInt64,
                         thresholds t: LowSpaceThresholds) -> LowSpaceLevel {
        guard total > 0 else { return .ok }
        let freePercent = Double(min(available, total)) * 100 / Double(total)
        func below(_ percent: Double, _ bytes: UInt64) -> Bool {
            freePercent < percent || available < bytes
        }
        func clear(_ percent: Double, _ bytes: UInt64) -> Bool {
            freePercent >= percent + percentMargin && available >= bytes + bytesMargin
        }
        let critical = below(t.criticalFreePercent, t.criticalFreeBytes)
        let warning = below(t.warnFreePercent, t.warnFreeBytes)
        switch previous {
        case .ok:
            return critical ? .critical : warning ? .warning : .ok
        case .warning:
            return critical ? .critical : clear(t.warnFreePercent, t.warnFreeBytes) ? .ok : .warning
        case .critical:
            if !clear(t.criticalFreePercent, t.criticalFreeBytes) { return .critical }
            return clear(t.warnFreePercent, t.warnFreeBytes) ? .ok : .warning
        }
    }
}
