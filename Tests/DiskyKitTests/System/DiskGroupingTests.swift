import Foundation
import Testing
@testable import DiskyKit

@Suite struct DiskGroupingTests {
    func volume(_ path: String, _ name: String, disk: String, format: String = "apfs",
                total: UInt64 = 1_000, available: UInt64 = 400, important: UInt64? = nil, uuid: String? = nil,
                internal isInternal: Bool = false, browsable: Bool = true, startup: Bool = false) -> VolumeInfo {
        VolumeInfo(mountPoint: URL(fileURLWithPath: path), name: name, uuid: uuid ?? "UUID-\(name)", wholeDisk: disk,
                   total: total, available: available, availableForImportantUsage: important, isInternal: isInternal,
                   isBrowsable: browsable, isStartup: startup, format: format)
    }

    /// This Mac: the internal startup container, the SSD container with three volumes, an HFS stick.
    var mac: [VolumeInfo] {
        [
            volume("/", "Macintosh HD", disk: "disk3", total: 2_000, available: 900, internal: true, startup: true),
            volume("/System/Volumes/Data", "Macintosh HD - Data", disk: "disk3", total: 2_000, available: 900, internal: true, browsable: false, startup: true),
            volume("/System/Volumes/VM", "VM", disk: "disk3", total: 2_000, available: 900, internal: true, browsable: false),
            volume("/System/Volumes/Preboot", "Preboot", disk: "disk3", total: 2_000, available: 900, internal: true, browsable: false),
            volume("/Library/Developer/CoreSimulator/Volumes/iOS_1", "iOS", disk: "disk5", browsable: false),
            volume("/Users/me/dev", "dev", disk: "disk7", browsable: false),
            volume("/Volumes/External", "External", disk: "disk7"),
            volume("/Users/me/scratch", "scratch", disk: "disk7", browsable: false),
            volume("/Volumes/Backup", "Backup", disk: "disk8", format: "hfs", total: 500, available: 100),
        ]
    }

    @Test func oneApfsContainerIsOneDiskWithTheContainersCapacityNeverTheSum() {
        let ssd = DiskGrouping.group(mac).first { $0.id == "disk7" }
        #expect(ssd?.volumes.count == 3)
        #expect(ssd?.total == 1_000, "not 3 000")
        #expect(ssd?.available == 400)
        #expect(ssd?.name == "External", "the first browsable volume names the disk")
        #expect(ssd?.volumes.map(\.mountPoint.path) == ["/Users/me/dev", "/Users/me/scratch", "/Volumes/External"])
        #expect(ssd?.isInternal == false && ssd?.isStartup == false)
        #expect(ssd?.usedFraction == 0.6)
    }

    @Test func theStartupDiskKeepsRootAndDataAndDropsTheOsVolumes() {
        let disks = DiskGrouping.group(mac)
        let startup = disks.first
        #expect(startup?.id == "disk3" && startup?.isStartup == true && startup?.isInternal == true)
        #expect(startup?.name == "Macintosh HD", "the startup volume names the disk")
        #expect(startup?.volumes.map(\.mountPoint.path) == ["/", "/System/Volumes/Data"])
        #expect(startup?.total == 2_000 && startup?.available == 900)
    }

    @Test func aNonApfsVolumeIsItsOwnDiskAndSimulatorVolumesAreDropped() {
        let disks = DiskGrouping.group(mac)
        #expect(disks.map(\.id) == ["disk3", "disk7", "disk8"])
        let stick = disks.last
        #expect(stick?.name == "Backup" && stick?.total == 500 && stick?.available == 100)
    }

    @Test func twoPartitionsOfOneNonApfsDriveAreTwoDisks() {
        let disks = DiskGrouping.group([
            volume("/Volumes/A", "A", disk: "disk9", format: "exfat", total: 100, available: 10),
            volume("/Volumes/B", "B", disk: "disk9", format: "exfat", total: 200, available: 20),
        ])
        #expect(disks.count == 2)
        #expect(Set(disks.map(\.total)) == [100, 200])
        #expect(Set(disks.map(\.id)).count == 2)
    }

    @Test func orderIsStartupThenInternalThenByDiskNumber() {
        let disks = DiskGrouping.group([
            volume("/Volumes/ext12", "e12", disk: "disk12"), volume("/Volumes/ext9", "e9", disk: "disk9"),
            volume("/Volumes/int", "int", disk: "disk4", internal: true),
            volume("/", "Boot", disk: "disk20", internal: true, startup: true),
        ])
        #expect(disks.map(\.id) == ["disk20", "disk4", "disk9", "disk12"])
    }

    @Test func aDiskWithOnlyNobrowseVolumesStillGetsAName() {
        let disks = DiskGrouping.group([volume("/Users/me/work", "work", disk: "disk6", browsable: false)])
        #expect(disks.map(\.name) == ["work"])
    }

    @Test func usedFractionIsClamped() {
        func disk(total: UInt64, available: UInt64) -> DiskInfo {
            DiskInfo(id: "d", name: "d", volumes: [], total: total, available: available, isInternal: false, isStartup: false)
        }
        #expect(disk(total: 0, available: 0).usedFraction == 0)
        #expect(disk(total: 100, available: 250).usedFraction == 0)
        #expect(disk(total: 100, available: 0).usedFraction == 1)
        #expect(disk(total: 200, available: 50).usedFraction == 0.75)
    }

    @Test func purgeableIsTheImportantUsageSurplus() {
        let disks = DiskGrouping.group([
            volume("/", "HD", disk: "disk3", total: 1_000, available: 300, important: 450, startup: true),
            volume("/System/Volumes/Data", "Data", disk: "disk3", total: 1_000, available: 300, important: 0, browsable: false, startup: true),
        ])
        #expect(disks[0].purgeable == 150)
        #expect(DiskGrouping.group([volume("/Volumes/x", "x", disk: "disk9")])[0].purgeable == nil)
    }

    @Test func wholeDiskOfABSDName() {
        #expect(DiskGrouping.wholeDisk(ofBSDName: "disk3s1s1") == "disk3")
        #expect(DiskGrouping.wholeDisk(ofBSDName: "disk12s2") == "disk12")
        #expect(DiskGrouping.wholeDisk(ofBSDName: "disk7") == "disk7")
    }

    @Test func aCatalogOverAFakeMountTable() {
        let catalog = SystemDiskCatalog(mounts: { mac })
        #expect(catalog.disks().map(\.name) == ["Macintosh HD", "External", "Backup"])
    }

    // MARK: foreign mount points (R3a)

    @Test func theStartupDisksHomeContainsTheSsdsMounts() {
        let disks = DiskGrouping.group(mac)
        let hd = disks[0], ssd = disks[1]
        let home = URL(fileURLWithPath: "/Users/me")
        #expect(foreignMountPrefixes(inside: home, of: hd, all: disks) == ["/Users/me/dev", "/Users/me/scratch"])
        #expect(foreignMountPrefixes(inside: home, of: ssd, all: disks) == [], "the SSD's roots hold no foreign mounts of HD")
        #expect(foreignMountPrefixes(inside: URL(fileURLWithPath: "/Volumes/External"), of: ssd, all: disks) == [])
    }

    @Test func aRootOfTheWholeDriveExcludesEveryOtherDisksMounts() {
        let disks = DiskGrouping.group(mac)
        #expect(foreignMountPrefixes(inside: URL(fileURLWithPath: "/"), of: disks[0], all: disks)
                == ["/Users/me/dev", "/Users/me/scratch", "/Volumes/Backup", "/Volumes/External"])
    }

    @Test func aRootThatIsAForeignMountItselfOrJustSharesAPrefixIsNotMatched() {
        let disks = DiskGrouping.group(mac)
        #expect(foreignMountPrefixes(inside: URL(fileURLWithPath: "/Users/me/dev"), of: disks[0], all: disks) == [])
        #expect(foreignMountPrefixes(inside: URL(fileURLWithPath: "/Users/m"), of: disks[0], all: disks) == [])
        #expect(foreignMountPrefixes(inside: URL(fileURLWithPath: "/Users/me/"), of: disks[0], all: disks).count == 2)
    }
}
