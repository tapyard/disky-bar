import Foundation
import Testing
@testable import DiskyKit

@Suite struct AppSettingsTests {
    @Test func defaultsAreThePlansDefaults() {
        let s = AppSettings()
        #expect(s.schedule == .daily && s.onlyOnPower && s.physical)
        #expect(s.keepLastScans == 3)
        #expect(s.statusItemStyle == StatusItemStyle() && s.statusItemStyle.preset == .compact && !s.showDisconnectedDisks)
        #expect(s.launchAtLogin && s.diskyPath == nil && s.disks.isEmpty)
        #expect(s.growthAlertBytes == 10_000_000_000)
        #expect(s.thresholds.warnFreePercent == 15 && s.thresholds.warnFreeBytes == 30_000_000_000)
        #expect(s.thresholds.criticalFreePercent == 5 && s.thresholds.criticalFreeBytes == 10_000_000_000)
        #expect(s.cleanupCategories == ["node_modules", "target", "pycache", "next", "venv", "gradle", "pytest"])
        #expect(!s.cleanupCategories.contains("dist") && !s.cleanupCategories.contains("build"))
    }

    @Test func roundTrip() throws {
        var s = AppSettings()
        s.disks = [DiskSetting(volumeUUIDs: ["A", "B"], shortName: "SSD", isWatched: true, scanRoots: ["/Volumes/x"]),
                   DiskSetting(volumeUUIDs: [], fallbackID: "disk9", shortName: "USB", isWatched: false)]
        s.schedule = .weekly
        s.statusItemStyle.customize { $0.value = .percentUsed; $0.barWidth = 6 }
        s.diskyPath = "/opt/disky"
        s.cleanupCategories.insert("dist")
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(decoded == s)
    }

    @Test func anOlderFileWithMissingKeysGetsDefaults() throws {
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"schedule":"off","somethingNew":1}"#.utf8))
        var expected = AppSettings()
        expected.schedule = .off
        #expect(decoded == expected)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)) == AppSettings())
    }

    @Test func keepLastScansStaysInTwoToTen() throws {
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data(#"{"keepLastScans":1}"#.utf8)).keepLastScans == 2)
        #expect(try JSONDecoder().decode(AppSettings.self, from: Data(#"{"keepLastScans":99}"#.utf8)).keepLastScans == 10)
        var s = AppSettings()
        s.keepLastScans = 0
        #expect(s.keepLastScans == 2)
    }

    @Test func nestedTypesTolerateMissingKeys() throws {
        let json = #"""
        {"thresholds":{"warnFreePercent":10},
         "disks":[{"volumeUUIDs":["A"],"shortName":"SSD"}, {}],
         "menuBarText":"somethingNew","schedule":"monthly","unknown":{"x":1}}
        """#
        let s = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(s.thresholds.warnFreePercent == 10)
        #expect(s.thresholds.warnFreeBytes == 30_000_000_000 && s.thresholds.criticalFreePercent == 5)
        #expect(s.disks == [DiskSetting(volumeUUIDs: ["A"], shortName: "SSD", isWatched: false),
                            DiskSetting(volumeUUIDs: [], shortName: "", isWatched: false)])
        #expect(s.statusItemStyle == StatusItemStyle() && s.schedule == .daily, "an unknown value falls back to the default")
    }
}

@Suite struct StatusItemStyleSettingsTests {
    func decode(_ json: String) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    }

    @Test func theOldMenuBarTextMigratesIntoAStyle() throws {
        let free = try decode(#"{"menuBarText":"freeGB"}"#).statusItemStyle
        #expect(free == .make(.compact) && free.preset == .compact)
        let percent = try decode(#"{"menuBarText":"percentUsed"}"#).statusItemStyle
        #expect(percent.preset == .custom && percent.showBar && percent.barWidth == 3 && percent.name == .above && percent.value == .percentUsed)
        let none = try decode(#"{"menuBarText":"none"}"#).statusItemStyle
        #expect(none == .make(.barOnly) && none.preset == .barOnly)
    }

    @Test func aFileWithoutTheFieldOrTheOldSettingGetsTheDefault() throws {
        #expect(try decode("{}").statusItemStyle == StatusItemStyle())
        #expect(try decode(#"{"schedule":"off"}"#).statusItemStyle.preset == .compact)
        #expect(try decode(#"{"menuBarText":"somethingNew"}"#).statusItemStyle == StatusItemStyle())
    }

    @Test func theStyleWinsOverTheOldSettingAndRoundTrips() throws {
        var s = AppSettings()
        s.statusItemStyle.customize { $0 = .init(showBar: true, barWidth: 6, name: .verticalLeft, value: .numberUnit) }
        let data = try JSONEncoder().encode(s)
        #expect(!String(decoding: data, as: UTF8.self).contains("menuBarText"), "the old key is not written any more")
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == s)
        let both = try decode(#"{"menuBarText":"none","statusItemStyle":{"preset":"wide","showBar":true,"barWidth":5,"name":"inlineLeft","value":"numberUnit"}}"#)
        #expect(both.statusItemStyle == .make(.wide))
        for preset in StatusItemPreset.presets {
            var p = AppSettings()
            p.statusItemStyle.select(preset)
            #expect(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(p)).statusItemStyle.preset == preset)
        }
    }

    @Test func aDamagedStyleIsRepairedFieldByField() throws {
        let odd = try decode(#"{"statusItemStyle":{"preset":"wide","showBar":true,"barWidth":99,"name":"sideways","value":"number"}}"#).statusItemStyle
        #expect(odd.barWidth == 8 && odd.name == .above && odd.value == .number)
        #expect(odd.preset == .custom, "the controls are no longer the preset's own")
        #expect(try decode(#"{"statusItemStyle":"nonsense"}"#).statusItemStyle == StatusItemStyle())
        let invisible = try decode(#"{"statusItemStyle":{"showBar":false,"name":"none","value":"none"}}"#).statusItemStyle
        #expect(invisible.isVisible && invisible.showBar)
        #expect(try decode(#"{"statusItemStyle":{"barWidth":1}}"#).statusItemStyle.barWidth == 2)
    }
}
