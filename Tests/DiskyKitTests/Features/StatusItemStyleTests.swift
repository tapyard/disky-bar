import Foundation
import Testing
@testable import DiskyKit

/// Stand-in for the AppKit fonts: a fixed width per character and role.
struct FakeMetrics: GlyphTextMetrics {
    func width(_ text: String, _ font: GlyphFont) -> Double {
        let n = Double(text.count)
        switch font {
        case .caption: return 4 * n
        case .value: return 6 * n
        case .inlineName: return 5 * n
        case .soloName: return 6 * n
        case .vertical(let size): return size * 0.6 * n
        }
    }
}

@Suite struct StatusItemStyleTests {
    let en = Locale(identifier: "en_US")

    func entry(available: UInt64 = 545 * Mac.gb, total: UInt64 = 995 * Mac.gb, short: String = "HD") -> DiskEntry {
        let volume = Mac.volume("/", "Macintosh HD", disk: "disk3", total: total, available: available, startup: true)
        return DiskEntry(setting: DiskSetting(volumeUUIDs: ["U"], shortName: short, isWatched: true), disk: DiskGrouping.group([volume])[0])
    }

    func layout(_ style: StatusItemStyle, _ e: DiskEntry? = nil, level: LowSpaceLevel = .ok) -> GlyphLayout {
        GlyphLayout.make(DiskGlyph.content(for: e ?? entry(), level: level, style: style, scale: 2, locale: en), metrics: FakeMetrics())
    }

    // MARK: presets

    @Test func thePresetsAreInTheListedOrderAndTheirComponentsAreRight() {
        #expect(StatusItemPreset.presets == [.barOnly, .numberOnly, .compact, .vorssaint, .text, .wide])
        func parts(_ p: StatusItemPreset) -> [String] {
            let s = StatusItemStyle.make(p)
            return ["\(s.showBar)", "\(s.barWidth)", "\(s.name)", "\(s.value)"]
        }
        #expect(parts(.barOnly) == ["true", "3", "none", "none"])
        #expect(parts(.numberOnly) == ["false", "3", "none", "number"])
        #expect(parts(.compact) == ["true", "3", "above", "number"])
        #expect(parts(.vorssaint) == ["true", "3", "verticalLeft", "number"])
        #expect(parts(.text) == ["false", "3", "above", "numberUnit"])
        #expect(parts(.wide) == ["true", "5", "inlineLeft", "numberUnit"])
        #expect(StatusItemStyle() == .make(.compact), "Compact stays the default")
    }

    @Test func widthsGrowFromTheNarrowestPresetToTheWidestOnTheSameValues() {
        let widths = StatusItemPreset.presets.map { layout(.make($0)).width }
        #expect(widths == widths.sorted() && Set(widths).count == widths.count, "strictly increasing: \(widths)")
        #expect(widths.first == 3, "the bar alone is as wide as the bar")
    }

    // MARK: layout of every combination

    @Test func everyCombinationLaysOutLeftToRightWithoutOverlapAndWithinItsWidth() {
        let e = entry()
        for showBar in [true, false] {
            for barWidth in StatusItemStyle.barWidthRange {
                for name in NamePlacement.allCases {
                    for value in ValueFormat.allCases {
                        var style = StatusItemStyle()
                        style.customize { $0 = .init(showBar: showBar, barWidth: barWidth, name: name, value: value) }
                        let l = layout(style, e)
                        #expect(l.width > 0 && l.width == l.width.rounded(), "\(style)")
                        var edge = 0.0
                        for (x, w) in [(l.vertical?.x, l.vertical?.width), (l.barX, style.showBar ? l.barWidth : nil), (l.text?.x, l.text?.width)] {
                            guard let x, let w else { continue }
                            #expect(x >= edge, "no overlap: \(style)")
                            edge = x + w + GlyphLayout.gap
                        }
                        #expect(edge - GlyphLayout.gap <= l.width && l.width == edge - GlyphLayout.gap, "the item ends with its last component: \(style)")
                        #expect((l.barX != nil) == style.showBar && (l.vertical != nil) == (name == .verticalLeft))
                    }
                }
            }
        }
    }

    @Test func nothingVisibleIsUnreachable() {
        for showBar in [true, false] {
            for name in NamePlacement.allCases {
                for value in ValueFormat.allCases {
                    var style = StatusItemStyle()
                    style.customize { $0 = .init(showBar: showBar, barWidth: 3, name: name, value: value) }
                    #expect(style.isVisible && layout(style).width > 0)
                    if !showBar && name == .none && value == .none { #expect(style.showBar, "the bar comes back") }
                }
            }
        }
        let json = #"{"showBar":false,"name":"none","value":"none"}"#
        let decoded = try? JSONDecoder().decode(StatusItemStyle.self, from: Data(json.utf8))
        #expect(decoded?.showBar == true && decoded?.isVisible == true)
    }

    @Test func theBarWidthIsTwoToEight() {
        for (asked, got) in [(1, 2), (2, 2), (3, 3), (8, 8), (9, 8), (-4, 2)] {
            var style = StatusItemStyle()
            style.customize { $0.barWidth = asked }
            #expect(style.barWidth == got)
        }
        for w in [2, 3, 8] {
            var style = StatusItemStyle.make(.barOnly)
            style.customize { $0.barWidth = w }
            #expect(layout(style).width == Double(w) && layout(style).barWidth == Double(w))
        }
        var wide = StatusItemStyle.make(.compact), thin = wide
        wide.customize { $0.barWidth = 8 }
        thin.customize { $0.barWidth = 2 }
        #expect(layout(wide).width - layout(thin).width == 6, "only the bar changes")
    }

    @Test func theVerticalNameFitsTheHeightForOneToFourLettersAndIsNeverClipped() {
        var sizes: [Double] = []
        for name in ["H", "HD", "SSD", "BACK", "EXTERNAL"] {
            let v = GlyphLayout.verticalName(name)
            #expect(v.letters.count == min(name.count, 4) && v.letters.joined() == String(name.uppercased().prefix(4)))
            let total = v.pitch * Double(v.letters.count)
            #expect(v.pitch <= GlyphLayout.maxVerticalPitch && total <= GlyphLayout.verticalBudget && total <= GlyphLayout.height)
            sizes.append(v.fontSize)
            var style = StatusItemStyle.make(.vorssaint)
            style.customize { $0.barWidth = 6 }
            let l = layout(style, entry(short: name))
            #expect(l.vertical?.totalHeight ?? 0 <= GlyphLayout.height - 2 && l.vertical?.letters == v.letters)
        }
        #expect(sizes[0] == sizes[1] && sizes[1] >= 6 && sizes[2] >= 6, "up to three letters stay tiny but legible")
        #expect(sizes[3] < sizes[2] && sizes[4] == sizes[3], "four letters shrink; a longer name is cut to four")
    }

    @Test func aWidthChangesOnlyWithTheNumberOfDigits() {
        for preset in StatusItemPreset.presets {
            let a = layout(.make(preset), entry(available: 545 * Mac.gb)).width
            #expect(a == layout(.make(preset), entry(available: 111 * Mac.gb)).width, "\(preset): 545 → 111")
            #expect(a == layout(.make(preset), entry(available: 999 * Mac.gb)).width)
        }
        let three = layout(.make(.numberOnly), entry(available: 545 * Mac.gb)).width
        let two = layout(.make(.numberOnly), entry(available: 45 * Mac.gb)).width
        #expect(two < three, "fewer digits, narrower")
    }

    @Test func theNameAloneAndTheValueAloneAreVisibleItems() {
        var nameOnly = StatusItemStyle()
        nameOnly.customize { $0 = .init(showBar: false, barWidth: 3, name: .above, value: .none) }
        #expect(layout(nameOnly).text?.content == .name("HD"))
        var verticalOnly = StatusItemStyle()
        verticalOnly.customize { $0 = .init(showBar: false, barWidth: 3, name: .verticalLeft, value: .none) }
        let l = layout(verticalOnly)
        #expect(l.text == nil && l.barX == nil && l.vertical != nil && l.width == l.vertical?.width)
    }

    // MARK: content

    @Test func theValueFollowsTheStyle() {
        func value(_ v: ValueFormat, _ e: DiskEntry? = nil) -> String {
            var s = StatusItemStyle(); s.customize { $0.value = v }
            return DiskGlyph.content(for: e ?? entry(), level: .ok, style: s, scale: 2, locale: en).value
        }
        #expect(value(.number) == "545" && value(.numberUnit) == "545 GB" && value(.percentUsed) == "45%" && value(.none) == "")
        #expect(value(.number, entry(available: 7_400_000_000)) == "7.4" && value(.numberUnit, entry(available: 7_400_000_000)) == "7.4 GB")
        let template = DiskGlyph.content(for: entry(), level: .ok, style: .make(.wide), scale: 2, locale: en).widthTemplate
        #expect(template == "888 GB")
    }

    @Test func theNameIsLeftOutWhenTheStyleHasNone() {
        let c = DiskGlyph.content(for: entry(), level: .ok, style: .make(.numberOnly), scale: 2, locale: en)
        #expect(c.caption.isEmpty && c.value == "545")
        #expect(DiskGlyph.content(for: entry(), level: .ok, style: .make(.vorssaint), scale: 2, locale: en).caption == "HD")
    }

    @Test func withoutABarNothingIsFilledAndAStyleChangeRedraws() {
        let withBar = DiskGlyph.content(for: entry(), level: .ok, style: .make(.compact), scale: 2, locale: en)
        let noBar = DiskGlyph.content(for: entry(), level: .ok, style: .make(.numberOnly), scale: 2, locale: en)
        #expect(withBar.fillPixels == 13 && noBar.fillPixels == 0)
        var tracker = GlyphTracker()
        #expect(tracker.changed(["d": withBar]).count == 1 && tracker.changed(["d": withBar]).isEmpty)
        var wider = StatusItemStyle.make(.compact)
        wider.customize { $0.barWidth = 6 }
        #expect(tracker.changed(["d": DiskGlyph.content(for: entry(), level: .ok, style: wider, scale: 2, locale: en)]) == ["d"])
    }

    @Test func aDisconnectedDiskShowsADashOnlyWhereThereIsAValue() {
        let gone = DiskEntry(setting: DiskSetting(volumeUUIDs: ["U"], shortName: "SSD", isWatched: true), disk: nil)
        #expect(DiskGlyph.content(for: gone, level: .ok, style: .make(.compact), scale: 2).value == "–")
        #expect(DiskGlyph.content(for: gone, level: .ok, style: .make(.barOnly), scale: 2).value.isEmpty)
    }

    // MARK: presets and Custom

    @Test func selectingAPresetSetsTheControlsAndChangingAControlSelectsCustom() {
        var style = StatusItemStyle()
        #expect(style.preset == .compact)
        style.select(.wide)
        #expect(style.preset == .wide && style.showBar && style.barWidth == 5 && style.name == .inlineLeft && style.value == .numberUnit)
        style.customize { $0.barWidth = 6 }
        #expect(style.preset == .custom && style.barWidth == 6 && style.name == .inlineLeft, "the rest is kept")
        style.customize { $0.barWidth = 5 }
        #expect(style.preset == .custom, "back to a preset's values is still the person's own style")
        style.select(.vorssaint)
        #expect(style == .make(.vorssaint))
        style.select(.custom)
        #expect(style.preset == .custom && style.name == .verticalLeft, "Custom starts from what is shown")
        for control in [{ (c: inout StatusItemStyle.Controls) in c.showBar = false }, { $0.name = .none }, { $0.value = .percentUsed }] {
            var s = StatusItemStyle.make(.compact)
            s.customize(control)
            #expect(s.preset == .custom)
        }
    }
}
