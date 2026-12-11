import Foundation
import Testing
@testable import DiskyKit

@Suite struct LowSpaceTests {
    let gb = Mac.gb
    let total = 1000 * Mac.gb  // warn below 15 % = 150 GB, critical below 5 % = 50 GB
    let t = LowSpaceThresholds()

    func run(_ steps: [UInt64]) -> [LowSpaceLevel] {
        var monitor = LowSpaceMonitor()
        return steps.map { free in
            _ = monitor.update(key: "d", total: total, available: free * gb, thresholds: t)
            return monitor.level(for: "d")
        }
    }

    @Test func crossingDownwardsEntersWarningThenCritical() {
        #expect(run([200, 151, 149, 60, 49]) == [.ok, .ok, .warning, .warning, .critical])
    }

    @Test func aLevelIsLeftOnlyOnePointAndOneGBAboveItsThreshold() {
        // warning entered at 149; free 150–159 GB (< 16 %) stays warning, 160 leaves.
        #expect(run([149, 150, 159, 160]) == [.warning, .warning, .warning, .ok])
        // critical entered at 49; 50–59 stays, 60 drops to warning (still < 15 %), 160 clears.
        #expect(run([49, 50, 59, 60, 159, 160]) == [.critical, .critical, .critical, .warning, .warning, .ok])
    }

    @Test func theByteThresholdsCountToo() {
        // a 100 GB disk: 30 GB warning is 30 %, 10 GB critical is 10 %.
        var monitor = LowSpaceMonitor()
        func level(_ free: UInt64) -> LowSpaceLevel {
            _ = monitor.update(key: "d", total: 100 * gb, available: free * gb, thresholds: t)
            return monitor.level(for: "d")
        }
        #expect([level(40), level(29), level(9)] == [.ok, .warning, .critical])
    }

    @Test func onlyAWorseLevelNotifiesAndOnlyOnce() {
        var monitor = LowSpaceMonitor()
        func change(_ free: UInt64) -> LowSpaceMonitor.Change? {
            monitor.update(key: "d", total: total, available: free * gb, thresholds: t)
        }
        #expect(change(300) == nil)
        #expect(change(149)?.isWorse == true)
        #expect(change(140) == nil, "no repeat while it stays low")
        #expect(change(40)?.isWorse == true, "warning → critical")
        #expect(change(70)?.isWorse == false, "recovering is a change, not an alert")
        #expect(change(300)?.level == .ok)
        #expect(change(100)?.isWorse == true, "an alert again after it went back above")
    }

    @Test func disksAreIndependentAndForgottenWhenUnwatched() {
        var monitor = LowSpaceMonitor()
        _ = monitor.update(key: "a", total: total, available: 10 * gb, thresholds: t)
        #expect(monitor.level(for: "a") == .critical && monitor.level(for: "b") == .ok)
        monitor.keep(only: ["b"])
        #expect(monitor.level(for: "a") == .ok)
    }

    @Test func aDiskWithoutCapacityIsOk() {
        var monitor = LowSpaceMonitor()
        #expect(monitor.update(key: "z", total: 0, available: 0, thresholds: t) == nil)
    }
}

@Suite struct ScheduleLogicTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

    @Test func offIsNeverDue() {
        #expect(!ScheduleLogic.isDue(schedule: .off, lastScan: nil, lastFailure: nil, now: now))
    }

    @Test func dailyIsDueAfter24HoursOrWithoutAScan() {
        #expect(ScheduleLogic.isDue(schedule: .daily, lastScan: nil, lastFailure: nil, now: now))
        #expect(!ScheduleLogic.isDue(schedule: .daily, lastScan: ago(23), lastFailure: nil, now: now))
        #expect(ScheduleLogic.isDue(schedule: .daily, lastScan: ago(24), lastFailure: nil, now: now))
    }

    @Test func weeklyWaitsSevenDays() {
        #expect(!ScheduleLogic.isDue(schedule: .weekly, lastScan: ago(24 * 6), lastFailure: nil, now: now))
        #expect(ScheduleLogic.isDue(schedule: .weekly, lastScan: ago(24 * 7), lastFailure: nil, now: now))
    }

    @Test func aRecentFailureHoldsTheRootBackForAnHour() {
        #expect(!ScheduleLogic.isDue(schedule: .daily, lastScan: nil, lastFailure: ago(0.5), now: now))
        #expect(ScheduleLogic.isDue(schedule: .daily, lastScan: nil, lastFailure: ago(1.5), now: now))
    }
}

@Suite struct StatusItemToggleTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aClickClosesAnOpenPopoverAndOpensAClosedOne() {
        #expect(StatusItemToggle.decide(isShown: true, lastClosedAt: nil, now: now) == .close)
        #expect(StatusItemToggle.decide(isShown: false, lastClosedAt: nil, now: now) == .show)
    }

    @Test func theMouseUpOfAClosingClickDoesNotReopenIt() {
        #expect(StatusItemToggle.decide(isShown: false, lastClosedAt: now.addingTimeInterval(-0.1), now: now) == .ignore)
        #expect(StatusItemToggle.decide(isShown: false, lastClosedAt: now.addingTimeInterval(-0.3), now: now) == .show)
    }
}
