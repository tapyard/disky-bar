import Foundation
import Testing
@testable import DiskyKit

@Suite struct GlyphTests {
    let en = Locale(identifier: "en_US")
    let gb = Mac.gb
    var percentStyle: StatusItemStyle { var s = StatusItemStyle(); s.customize { $0.value = .percentUsed }; return s }

    @Test func freeTextIsGigabytesLikeFinder() {
        #expect(DiskGlyph.freeText(7_400_000_000, locale: en) == "7.4 GB")
        #expect(DiskGlyph.freeText(545 * gb, locale: en) == "545 GB")
        #expect(DiskGlyph.freeText(545_900_000_000, locale: en) == "545 GB", "rounded down")
        #expect(DiskGlyph.freeText(9_960_000_000, locale: en) == "9.9 GB", "below 10 GB it stays one decimal, rounded down")
        #expect(DiskGlyph.freeText(9_999_999_999, locale: en) == "9.9 GB")
        #expect(DiskGlyph.freeText(9_990_000_000, locale: en) == "9.9 GB")
        #expect(DiskGlyph.freeText(10_000_000_000, locale: en) == "10 GB")
        #expect(DiskGlyph.freeText(10_999_999_999, locale: en) == "10 GB")
        #expect(DiskGlyph.freeText(9_940_000_000, locale: en) == "9.9 GB")
        #expect(DiskGlyph.freeText(0, locale: en) == "0.0 GB")
        #expect(DiskGlyph.freeText(1500 * gb, locale: en) == "1500 GB", "no TB, no grouping")
        #expect(DiskGlyph.freeText(7_400_000_000, locale: Locale(identifier: "ru_RU")) == "7,4 GB")
    }

    @Test func percentUsedIsFloored() {
        #expect(DiskGlyph.percentUsed(total: 1000, available: 550) == 45)
        #expect(DiskGlyph.percentUsed(total: 1000, available: 551) == 44)
        #expect(DiskGlyph.percentUsed(total: 1000, available: 5000) == 0, "available clamps to the total")
        #expect(DiskGlyph.percentUsed(total: 0, available: 0) == 0)
    }

    @Test(arguments: [(0, 0), (45, 13), (93, 26), (100, 28)])
    func barFillAtScale2(percent: Int, pixels: Int) {
        let fill = DiskGlyph.fillPixels(total: 100, available: UInt64(100 - percent), barPixels: 28)
        #expect(fill == pixels)
    }

    @Test func barFillAtScale1AndTinyUse() {
        #expect(DiskGlyph.fillPixels(total: 100, available: 55, barPixels: 14) == 6)
        #expect(DiskGlyph.fillPixels(total: 1_000_000, available: 999_999, barPixels: 28) == 1, "used space is never invisible")
        #expect(DiskGlyph.fillPixels(total: 0, available: 0, barPixels: 28) == 0)
    }

    func entry(available: UInt64, total: UInt64 = 1000 * Mac.gb, short: String = "HD") -> DiskEntry {
        let volume = Mac.volume("/", "Macintosh HD", disk: "disk3", total: total, available: available, startup: true)
        let disk = DiskGrouping.group([volume])[0]
        return DiskEntry(setting: DiskSetting(volumeUUIDs: ["U"], shortName: short, isWatched: true), disk: disk)
    }

    @Test func contentFollowsTheTextMode() {
        let e = entry(available: 545 * gb)
        let free = DiskGlyph.content(for: e, level: .ok, style: StatusItemStyle(), scale: 2, locale: en)
        #expect(free.caption == "HD" && free.value == "545" && free.barPixels == 28 && free.fillPixels == 13)
        #expect(free.widthTemplate == "888")
        let small = DiskGlyph.content(for: entry(available: 7_400_000_000), level: .ok, style: StatusItemStyle(), scale: 2, locale: en)
        #expect(small.value == "7.4" && small.widthTemplate == "8.8")
        let percent = DiskGlyph.content(for: e, level: .ok, style: percentStyle, scale: 2, locale: en)
        #expect(percent.value == "45%" && percent.caption == "HD")
        let none = DiskGlyph.content(for: e, level: .ok, style: .make(.barOnly), scale: 2, locale: en)
        #expect(none.value.isEmpty && none.caption.isEmpty && none.fillPixels == 13)
    }

    @Test func theItemTextHasNoUnitAndTheNumberFollowsTheSameRules() {
        #expect(DiskGlyph.freeNumber(545_900_000_000, locale: en) == "545")
        #expect(DiskGlyph.freeNumber(9_960_000_000, locale: en) == "9.9")
        #expect(DiskGlyph.freeNumber(10_000_000_000, locale: en) == "10")
        #expect(DiskGlyph.freeNumber(0, locale: en) == "0.0")
        #expect(DiskGlyph.freeNumber(7_400_000_000, locale: Locale(identifier: "ru_RU")) == "7,4")
        #expect(DiskGlyph.freeText(7_400_000_000, locale: en) == "7.4 GB", "the unit stays where there is room: tooltip, Overview")
        for gb in [545, 35, 9, 0] as [UInt64] {
            let c = DiskGlyph.content(for: entry(available: gb * Mac.gb), level: .ok, style: StatusItemStyle(), scale: 2, locale: en)
            #expect(!c.value.contains("GB") && !c.value.contains(" "))
        }
    }

    @Test func theBarIsThreePointsWide() {
        #expect(StatusItemStyle().barWidth == 3 && DiskGlyph.barHeight == 14)
    }

    @Test func theTooltipCarriesTheUnitTheTotalAndThePercentage() {
        let e = entry(available: 545 * gb, total: 995 * gb)
        #expect(DiskGlyph.tooltip(for: e, locale: en) == "HD — 545 GB free of 995 GB (45 % used)")
        let small = entry(available: 7_400_000_000, total: 500 * gb, short: "SSD")
        #expect(DiskGlyph.tooltip(for: small, locale: en) == "SSD — 7.4 GB free of 500 GB (98 % used)")
        let gone = DiskEntry(setting: DiskSetting(volumeUUIDs: ["U"], shortName: "SSD", isWatched: true), disk: nil)
        #expect(DiskGlyph.tooltip(for: gone, locale: en) == "SSD — not connected")
        for entry in [e, small, gone] {
            #expect(DiskGlyph.accessibilityLabel(for: entry, locale: en) == DiskGlyph.tooltip(for: entry, locale: en), "VoiceOver reads the tooltip")
        }
        #expect(DiskGlyph.accessibilityLabel(for: e, locale: en) == "HD — 545 GB free of 995 GB (45 % used)", "free, total and percentage")
    }

    @Test func fillAt0And93And100Percent() {
        func fill(_ available: UInt64) -> Int {
            DiskGlyph.content(for: entry(available: available), level: .ok, style: StatusItemStyle(), scale: 2, locale: en).fillPixels
        }
        #expect(fill(1000 * gb) == 0 && fill(70 * gb) == 26 && fill(0) == 28)
    }

    @Test func warningAndCriticalTintTheBar() {
        let e = entry(available: 100 * gb)
        #expect(DiskGlyph.content(for: e, level: .ok, style: StatusItemStyle(), scale: 2).tint == .neutral)
        #expect(DiskGlyph.content(for: e, level: .warning, style: StatusItemStyle(), scale: 2).tint == .orange)
        #expect(DiskGlyph.content(for: e, level: .critical, style: StatusItemStyle(), scale: 2).tint == .red)
    }

    @Test func aDisconnectedDiskIsDimmedWithADash() {
        let e = DiskEntry(setting: DiskSetting(volumeUUIDs: ["U"], shortName: "SSD", isWatched: true), disk: nil)
        let c = DiskGlyph.content(for: e, level: .critical, style: StatusItemStyle(), scale: 2)
        #expect(c.dimmed && c.value == "–" && c.fillPixels == 0 && c.level == .ok)
    }

    @Test func theTrackerReportsOnlyWhatChanged() {
        var tracker = GlyphTracker()
        let a = DiskGlyph.content(for: entry(available: 545 * gb), level: .ok, style: StatusItemStyle(), scale: 2, locale: en)
        let b = DiskGlyph.content(for: entry(available: 100 * gb, short: "SSD"), level: .ok, style: StatusItemStyle(), scale: 2, locale: en)
        #expect(Set(tracker.changed(["a": a, "b": b])) == ["a", "b"])
        #expect(tracker.changed(["a": a, "b": b]).isEmpty)
        let a2 = DiskGlyph.content(for: entry(available: 100 * gb), level: .ok, style: StatusItemStyle(), scale: 2, locale: en)
        #expect(tracker.changed(["a": a2, "b": b]) == ["a"])
        #expect(tracker.changed(["a": a2]).isEmpty, "a removed item is forgotten")
        #expect(tracker.changed(["a": a2, "b": b]) == ["b"], "and drawn again when it returns")
    }
}
