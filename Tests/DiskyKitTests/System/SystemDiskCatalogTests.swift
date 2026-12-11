import Foundation
import Testing
@testable import DiskyKit

/// The real mount table of the machine running the tests.
@Suite struct SystemDiskCatalogTests {
    @Test func thisMacHasExactlyOneStartupDiskFirstAndConsistentNumbers() {
        let disks = SystemDiskCatalog().disks()
        print("DISKS on this Mac:")
        for d in disks {
            print("  \(d.id) “\(d.name)” total \(d.total) avail \(d.available) used \(Int(d.usedFraction * 100)) % internal \(d.isInternal) startup \(d.isStartup)"
                  + " purgeable \(d.purgeable.map(String.init) ?? "-")")
            for v in d.volumes {
                print("    \(v.mountPoint.path) “\(v.name)” \(v.format) uuid \(v.uuid ?? "-") browsable \(v.isBrowsable) avail \(v.available) important \(v.availableForImportantUsage.map(String.init) ?? "-")")
            }
        }
        #expect(disks.first?.isStartup == true)
        #expect(disks.filter(\.isStartup).count == 1)
        #expect(disks.first?.volumes.contains { $0.mountPoint.path == "/System/Volumes/Data" } == true)
        #expect(Set(disks.map(\.id)).count == disks.count)
        for d in disks {
            #expect(d.total > 0 && d.available <= d.total, "\(d.name)")
            #expect(!d.volumes.contains { $0.mountPoint.path.hasPrefix("/System/Volumes/") && $0.mountPoint.path != "/System/Volumes/Data" })
            if d.volumes.allSatisfy(\.isAPFS) { #expect(d.volumes.allSatisfy { $0.total == d.total }, "one APFS container, one capacity: \(d.name)") }
        }
    }

    @Test func powerSourceAnswers() {
        _ = SystemPowerSource().isOnACPower
    }
}
