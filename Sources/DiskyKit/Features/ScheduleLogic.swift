import Foundation

public enum ScheduleLogic {
    /// After a failed scan the root is left alone this long, so a root that cannot be read is not
    /// retried every 30 minutes.
    public static let failureBackoff: TimeInterval = 3600

    public static func interval(_ schedule: ScanSchedule) -> TimeInterval? {
        switch schedule {
        case .off: nil
        case .daily: 86_400
        case .weekly: 604_800
        }
    }

    /// A root is due when its newest snapshot is older than the interval (or there is none) and its
    /// last failed attempt is not recent.
    public static func isDue(schedule: ScanSchedule, lastScan: Date?, lastFailure: Date?, now: Date) -> Bool {
        guard let interval = interval(schedule) else { return false }
        if let lastFailure, now.timeIntervalSince(lastFailure) < failureBackoff { return false }
        guard let lastScan else { return true }
        return now.timeIntervalSince(lastScan) >= interval
    }
}
