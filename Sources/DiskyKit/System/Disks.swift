import Foundation

public struct VolumeInfo: Sendable, Equatable {
    public let mountPoint: URL
    public let name: String
    public let uuid: String?
    /// BSD whole disk, or the APFS container: "disk7".
    public let wholeDisk: String
    public let total: UInt64
    /// `volumeAvailableCapacity` (the "important usage" value is 0 on nobrowse volumes).
    public let available: UInt64
    /// `volumeAvailableCapacityForImportantUsage` (counts purgeable space); 0 or nil on nobrowse volumes.
    public let availableForImportantUsage: UInt64?
    public let isInternal: Bool
    public let isBrowsable: Bool
    /// The volume at `/` or the Data volume of the running system.
    public let isStartup: Bool
    /// File system type: "apfs", "hfs", "exfat", "msdos", …
    public let format: String

    public init(mountPoint: URL, name: String, uuid: String?, wholeDisk: String, total: UInt64,
                available: UInt64, availableForImportantUsage: UInt64? = nil, isInternal: Bool,
                isBrowsable: Bool, isStartup: Bool, format: String) {
        self.mountPoint = mountPoint
        self.name = name
        self.uuid = uuid
        self.wholeDisk = wholeDisk
        self.total = total
        self.available = available
        self.availableForImportantUsage = availableForImportantUsage
        self.isInternal = isInternal
        self.isBrowsable = isBrowsable
        self.isStartup = isStartup
        self.format = format
    }

    var isAPFS: Bool { format == "apfs" }

    /// The OS's own volumes (`/System/Volumes/VM`, Preboot, …; not Data) and simulator runtimes:
    /// not disks the person has. The sealed `/` is represented by the startup disk's Data volume.
    var isSystemMount: Bool {
        let path = mountPoint.path
        return (path.hasPrefix("/System/Volumes/") && path != "/System/Volumes/Data")
            || path.hasPrefix("/Library/Developer/CoreSimulator/")
    }
}

/// A physical disk or APFS container with all its mounted volumes.
public struct DiskInfo: Sendable, Equatable, Identifiable {
    /// `wholeDisk` at run time (it changes between connections; Settings match by volume UUIDs).
    public let id: String
    /// The startup volume's name, else the first browsable volume's.
    public let name: String
    public let volumes: [VolumeInfo]
    /// R8: the container's value, never a sum over volumes.
    public let total: UInt64
    public let available: UInt64
    public let isInternal: Bool
    public let isStartup: Bool

    public init(id: String, name: String, volumes: [VolumeInfo], total: UInt64, available: UInt64,
                isInternal: Bool, isStartup: Bool) {
        self.id = id
        self.name = name
        self.volumes = volumes
        self.total = total
        self.available = available
        self.isInternal = isInternal
        self.isStartup = isStartup
    }

    /// Used share, clamped to 0…1.
    public var usedFraction: Double {
        guard total > 0 else { return 0 }
        return Double(total - min(available, total)) / Double(total)
    }

    /// Space the system can free on demand (`important usage` − `available`), when known.
    public var purgeable: UInt64? {
        volumes.compactMap(\.availableForImportantUsage).max().flatMap { $0 > available ? $0 - available : nil }
    }
}

public protocol DiskCatalog: Sendable {
    /// The disks mounted now: startup disk first, then internal ones, then by BSD number.
    func disks() -> [DiskInfo]
}

enum DiskGrouping {
    /// Groups mounted volumes into disks. An APFS container is one disk and reports one
    /// capacity for all its volumes (take the largest, never the sum); any other volume is its
    /// own disk. System volumes are dropped; user nobrowse mounts (`~/dev`) are kept.
    static func group(_ mounts: [VolumeInfo]) -> [DiskInfo] {
        let volumes = mounts.filter { !$0.isSystemMount }
        let nonAPFSPerDisk = Dictionary(grouping: volumes.filter { !$0.isAPFS }, by: \.wholeDisk).mapValues(\.count)
        func key(_ v: VolumeInfo) -> String {
            v.isAPFS || nonAPFSPerDisk[v.wholeDisk] == 1 ? v.wholeDisk : "\(v.wholeDisk)#\(v.mountPoint.path)"
        }
        return Dictionary(grouping: volumes, by: key).map { id, members in
            let members = members.sorted { $0.mountPoint.path < $1.mountPoint.path }
            let named = members.first { $0.isStartup && $0.isBrowsable } ?? members.first(where: \.isBrowsable) ?? members[0]
            return DiskInfo(
                id: id, name: named.name, volumes: members,
                total: members.map(\.total).max() ?? 0, available: members.map(\.available).max() ?? 0,
                isInternal: members.contains(where: \.isInternal), isStartup: members.contains(where: \.isStartup))
        }
        .sorted { a, b in
            (a.isStartup ? 0 : a.isInternal ? 1 : 2, number(a.id), a.id) < (b.isStartup ? 0 : b.isInternal ? 1 : 2, number(b.id), b.id)
        }
    }

    /// "disk7s1" → 7
    private static func number(_ id: String) -> Int {
        Int(id.dropFirst(4).prefix { $0.isNumber }) ?? .max
    }

    /// "disk3s1s1" → "disk3"
    static func wholeDisk(ofBSDName name: String) -> String {
        "disk" + name.dropFirst(4).prefix { $0.isNumber }
    }
}

/// Mount points of volumes of *other* disks that lie inside `root` — scans cross mount points,
/// so results of `disk` must leave these out (R3a). Sorted, without `root` itself.
public func foreignMountPrefixes(inside root: URL, of disk: DiskInfo, all: [DiskInfo]) -> [String] {
    let rootPath = root.standardizedFileURL.path
    let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    let paths = all.filter { $0.id != disk.id }.flatMap(\.volumes).map { $0.mountPoint.standardizedFileURL.path }
    return Set(paths.filter { $0 != rootPath && $0.hasPrefix(rootPrefix) }).sorted()
}
