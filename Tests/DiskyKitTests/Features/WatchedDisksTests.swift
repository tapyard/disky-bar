import Foundation
import Testing
@testable import DiskyKit

@Suite struct WatchedDisksTests {
    var disks: [DiskInfo] { DiskGrouping.group(Mac.volumes) }

    func firstLaunch(_ disks: [DiskInfo]) -> (settings: [DiskSetting], matched: [DiskInfo?]) {
        DiskMatcher.reconcile([], with: disks) { DiskMatcher.watchedAtFirstLaunch($0, home: Mac.home) }
    }

    @Test func firstLaunchWatchesTheStartupDiskAndDisksMountedInTheHomeFolder() {
        let r = firstLaunch(disks)
        #expect(r.settings.map(\.shortName) == ["HD", "SSD", "BACK"])
        #expect(r.settings.map(\.isWatched) == [true, true, false], "Backup is listed, off")
        #expect(r.matched.compactMap { $0?.name } == ["Macintosh HD", "External", "Backup"])
        #expect(r.settings[1].volumeUUIDs.sorted() == ["UUID-External", "UUID-dev", "UUID-scratch"])
    }

    @Test func defaultScanRootsFollowTheDisk() {
        let r = firstLaunch(disks)
        let entries = zip(r.settings, r.matched).map { DiskEntry(setting: $0, disk: $1) }
        func roots(_ short: String) -> [String] { DiskMatcher.scanRoots(for: Mac.entry(short, in: entries), home: Mac.home).map(\.path) }
        #expect(roots("HD") == ["/Users/me"])
        #expect(roots("SSD") == ["/Users/me/dev", "/Users/me/scratch", "/Volumes/External"])
        #expect(roots("BACK") == ["/Volumes/Backup"])
    }

    @Test func aChosenScanRootReplacesTheDefaultsAndANestedDefaultIsDropped() {
        var setting = DiskSetting(volumeUUIDs: ["A"], shortName: "X", isWatched: true, scanRoots: ["/Volumes/X/a"])
        #expect(DiskMatcher.scanRoots(for: DiskEntry(setting: setting, disk: nil), home: Mac.home).map(\.path) == ["/Volumes/X/a"])
        setting.scanRoots = nil
        #expect(DiskMatcher.scanRoots(for: DiskEntry(setting: setting, disk: nil), home: Mac.home).isEmpty, "not connected, nothing to scan")
        let disk = DiskGrouping.group([Mac.volume("/Volumes/X", "X", disk: "disk9"), Mac.volume("/Volumes/X/inner", "inner", disk: "disk9")])[0]
        #expect(DiskMatcher.scanRoots(for: DiskEntry(setting: setting, disk: disk), home: Mac.home).map(\.path) == ["/Volumes/X"])
    }

    @Test func aReconnectedDiskIsFoundAgainByItsUUIDsUnderAnotherBSDName() {
        let saved = firstLaunch(disks).settings
        let moved = Mac.volumes.map { v in
            v.wholeDisk == "disk7"
                ? Mac.volume(v.mountPoint.path, v.name, disk: "disk11", total: 2000 * Mac.gb, browsable: v.isBrowsable)
                : v
        }
        let r = DiskMatcher.reconcile(saved, with: DiskGrouping.group(moved)) { _ in false }
        #expect(r.settings == saved, "nothing new, nothing changed")
        #expect(r.matched[1]?.id == "disk11")
    }

    @Test func aDiskThatIsGoneStaysListedAndUnmatched() {
        let saved = firstLaunch(disks).settings
        let without = DiskGrouping.group(Mac.volumes.filter { $0.wholeDisk != "disk8" })
        let r = DiskMatcher.reconcile(saved, with: without) { _ in false }
        #expect(r.settings == saved && r.matched[2] == nil && r.matched[0] != nil)
    }

    @Test func aRenamedVolumeKeepsThePersonsShortNameAndSettings() {
        var saved = firstLaunch(disks).settings
        saved[1].shortName = "Fast"
        saved[1].isWatched = false
        let renamed = Mac.volumes.map { v in
            v.name == "External" ? Mac.volume(v.mountPoint.path, "renamed", disk: "disk7", total: 2000 * Mac.gb, uuid: "UUID-External") : v
        }
        let r = DiskMatcher.reconcile(saved, with: DiskGrouping.group(renamed)) { _ in true }
        #expect(r.settings[1].shortName == "Fast" && !r.settings[1].isWatched)
        #expect(r.matched[1]?.name == "renamed")
    }

    @Test func aGrownContainerAppendsItsNewUUIDAndKeepsTheKey() {
        let saved = firstLaunch(disks).settings
        let key = saved[1].key
        let grown = Mac.volumes + [Mac.volume("/Volumes/extra", "extra", disk: "disk7", total: 2000 * Mac.gb)]
        let r = DiskMatcher.reconcile(saved, with: DiskGrouping.group(grown)) { _ in false }
        #expect(r.settings[1].volumeUUIDs.contains("UUID-extra") && r.settings[1].key == key)
        #expect(r.settings.count == 3)
    }

    @Test func aDiskWithoutUUIDsMatchesByItsBSDName() {
        let stick = [Mac.volume("/Volumes/USB", "USB", disk: "disk9", format: "msdos", uuid: .some(nil))]
        let first = DiskMatcher.reconcile([], with: DiskGrouping.group(stick)) { _ in false }
        #expect(first.settings[0].volumeUUIDs.isEmpty && first.settings[0].fallbackID == "disk9" && first.settings[0].key == "disk9")
        let again = DiskMatcher.reconcile(first.settings, with: DiskGrouping.group(stick)) { _ in false }
        #expect(again.settings.count == 1 && again.matched[0] != nil)
    }

    @Test func newDisksNeverStartWatchedAfterTheFirstLaunch() {
        let saved = firstLaunch(DiskGrouping.group(Array(Mac.volumes.prefix(2)))).settings
        let r = DiskMatcher.reconcile(saved, with: disks) { _ in false }
        #expect(r.settings.count == 3 && !r.settings[2].isWatched && r.settings[2].shortName == "BACK")
    }

    @Test func shortNamesStayUnique() {
        let two = [Mac.volume("/Volumes/A", "A", disk: "disk5"), Mac.volume("/Volumes/B", "B", disk: "disk6")]
        let r = DiskMatcher.reconcile([], with: DiskGrouping.group(two)) { _ in false }
        #expect(r.settings.map(\.shortName) == ["SSD", "SSD 2"])
    }
}
