import Foundation

public extension DiskSetting {
    /// Stable identity of a remembered disk: the first UUID it was ever seen with (UUIDs are only
    /// appended), else its BSD fallback. Used for status items, selection and per-disk state.
    var key: String { volumeUUIDs.first ?? fallbackID ?? shortName }
}

/// A disk the person has seen (R1): its saved setting, and the disk itself while it is connected.
public struct DiskEntry: Equatable, Sendable, Identifiable {
    public var setting: DiskSetting
    public var disk: DiskInfo?

    public init(setting: DiskSetting, disk: DiskInfo?) {
        self.setting = setting
        self.disk = disk
    }

    public var id: String { key }
    public var key: String { setting.key }
    public var isConnected: Bool { disk != nil }
    public var name: String { disk?.name ?? setting.shortName }
}

public enum DiskMatcher {
    /// Matches the saved disks with the connected ones by volume UUIDs (the BSD name changes between
    /// connections; a rename changes neither the UUIDs nor the person's short name), appends the UUIDs
    /// a known disk gained, and adds every disk not seen before — watched when `watchNew` says so.
    /// `matched[i]` is the connected disk of `settings[i]`, nil while it is not connected.
    public static func reconcile(_ saved: [DiskSetting], with disks: [DiskInfo],
                                 watchNew: (DiskInfo) -> Bool) -> (settings: [DiskSetting], matched: [DiskInfo?]) {
        var settings = saved
        var matched = [DiskInfo?](repeating: nil, count: saved.count)
        var claimed = Set<String>()
        func uuids(_ disk: DiskInfo) -> [String] { disk.volumes.compactMap(\.uuid) }

        for i in settings.indices {
            let known = Set(settings[i].volumeUUIDs)
            let disk = disks.first { disk in
                guard !claimed.contains(disk.id) else { return false }
                let ids = uuids(disk)
                return ids.isEmpty ? known.isEmpty && settings[i].fallbackID == disk.id : !known.isDisjoint(with: ids)
            }
            guard let disk else { continue }
            claimed.insert(disk.id)
            matched[i] = disk
            settings[i].volumeUUIDs += uuids(disk).filter { !known.contains($0) }
        }
        for disk in disks where !claimed.contains(disk.id) {
            let ids = uuids(disk)
            settings.append(DiskSetting(
                volumeUUIDs: ids, fallbackID: ids.isEmpty ? disk.id : nil,
                shortName: uniqueShortName(defaultShortName(for: disk), among: settings),
                isWatched: watchNew(disk)))
            matched.append(disk)
        }
        return (settings, matched)
    }

    /// First launch (R1): the startup disk and every disk with a volume mounted inside the home folder.
    public static func watchedAtFirstLaunch(_ disk: DiskInfo, home: URL) -> Bool {
        let prefix = home.standardizedFileURL.path + "/"
        return disk.isStartup || disk.volumes.contains { $0.mountPoint.standardizedFileURL.path.hasPrefix(prefix) }
    }

    /// `HD` for the startup disk, `SSD` for another APFS disk, else the first four letters of its name.
    public static func defaultShortName(for disk: DiskInfo) -> String {
        if disk.isStartup { return "HD" }
        if disk.volumes.contains(where: { $0.format == "apfs" }) { return "SSD" }
        return String(disk.name.prefix(4)).uppercased()
    }

    static func uniqueShortName(_ name: String, among settings: [DiskSetting]) -> String {
        let taken = Set(settings.map(\.shortName))
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains($0) }!
    }

    /// `folder` is `path` or an ancestor of it.
    static func contains(_ folder: String, _ path: String) -> Bool {
        folder == "/" || path == folder || path.hasPrefix(folder + "/")
    }

    /// One disk's roots without overlap: of two roots where one is inside (or equal to) the other,
    /// only the outer stays, so no file is scanned, counted or listed twice. Order is kept.
    public static func outermost(_ roots: [URL]) -> [URL] {
        var seen = Set<String>()
        let unique = roots.filter { seen.insert($0.standardizedFileURL.path).inserted }
        return unique.filter { root in
            !unique.contains { other in
                let a = other.standardizedFileURL.path, b = root.standardizedFileURL.path
                return a != b && contains(a, b)
            }
        }
    }

    /// The root of `roots` that `candidate` is inside, equal to, or contains; nil when there is none.
    public static func conflict(of candidate: URL, with roots: [URL]) -> URL? {
        let c = candidate.standardizedFileURL.path
        return roots.first { root in
            let r = root.standardizedFileURL.path
            return contains(r, c) || contains(c, r)
        }
    }

    /// Scan roots of a disk (R3): the person's, else `~` for the startup disk, else the mount point
    /// of each of its volumes (without roots nested in another root of the same disk). A disk that
    /// is not connected has none.
    public static func scanRoots(for entry: DiskEntry, home: URL) -> [URL] {
        if let custom = entry.setting.scanRoots {
            return outermost(custom.map { URL(fileURLWithPath: $0, isDirectory: true) })
        }
        guard let disk = entry.disk else { return [] }
        if disk.isStartup { return [home] }
        let mounts = Set(disk.volumes.map { $0.mountPoint.standardizedFileURL.path }).sorted()
        return outermost(mounts.map { URL(fileURLWithPath: $0, isDirectory: true) })
    }
}
