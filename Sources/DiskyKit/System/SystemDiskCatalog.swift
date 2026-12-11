import Darwin
import Foundation

/// The mounted volumes of this Mac (`getfsstat` + `URLResourceValues`), grouped into disks.
/// Every call reads fresh values (a new `URL` has no resource cache), so the 10 s refresh is current.
public struct SystemDiskCatalog: DiskCatalog {
    private let mounts: @Sendable () -> [VolumeInfo]

    public init() { self.mounts = Self.readMounts }

    /// `mounts` replaces the OS: tests feed a fake mount table.
    public init(mounts: @escaping @Sendable () -> [VolumeInfo]) { self.mounts = mounts }

    public func disks() -> [DiskInfo] { DiskGrouping.group(mounts()) }

    static func readMounts() -> [VolumeInfo] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        let size = Int32(MemoryLayout<Darwin.statfs>.stride * Int(count))
        let table = [Darwin.statfs](unsafeUninitializedCapacity: Int(count)) { buffer, filled in
            filled = Int(max(getfsstat(buffer.baseAddress, size, MNT_NOWAIT), 0))
        }
        return table.compactMap(volume)
    }

    private static let keys: Set<URLResourceKey> = [
        .volumeNameKey, .volumeUUIDStringKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        .volumeAvailableCapacityForImportantUsageKey, .volumeIsInternalKey, .volumeIsBrowsableKey,
    ]

    private static func volume(_ fs: statfs) -> VolumeInfo? {
        var fs = fs
        let mountPath = string(&fs.f_mntonname), device = string(&fs.f_mntfromname)
        // Local disks only: network shares, devfs, and snapshot mounts ("<name>@/dev/disk3s1") are not disks.
        guard fs.f_flags & UInt32(MNT_LOCAL) != 0, device.hasPrefix("/dev/disk") else { return nil }
        let url = URL(fileURLWithPath: mountPath, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity else { return nil }
        return VolumeInfo(
            mountPoint: url,
            name: values.volumeName ?? url.lastPathComponent,
            uuid: values.volumeUUIDString,
            wholeDisk: DiskGrouping.wholeDisk(ofBSDName: String(device.dropFirst("/dev/".count))),
            total: UInt64(max(total, 0)),
            available: UInt64(max(available, 0)),
            availableForImportantUsage: values.volumeAvailableCapacityForImportantUsage.map { UInt64(max($0, 0)) },
            isInternal: values.volumeIsInternal ?? false,
            isBrowsable: values.volumeIsBrowsable ?? true,
            isStartup: mountPath == "/" || mountPath == "/System/Volumes/Data",
            format: string(&fs.f_fstypename))
    }

    private static func string<T>(_ field: inout T) -> String {
        withUnsafeBytes(of: &field) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }
}
