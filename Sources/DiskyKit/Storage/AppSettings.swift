import Foundation

public enum ScanSchedule: String, Codable, Sendable, CaseIterable {
    case off, daily, weekly
}

/// The pre-R1b menu-bar text setting; only read, to migrate into `StatusItemStyle`.
public enum MenuBarText: String, Codable, Sendable, CaseIterable {
    case freeGB, percentUsed, none
}

/// A disk the person has seen in Settings. Remembered by the UUIDs of its volumes (the BSD name
/// changes between connections); the position in `AppSettings.disks` is the menu-bar order.
public struct DiskSetting: Codable, Sendable, Equatable {
    public var volumeUUIDs: [String]
    /// BSD container name when no volume has a UUID.
    public var fallbackID: String?
    public var shortName: String
    public var isWatched: Bool
    /// Absolute paths; nil = the defaults (R3): `~` for the startup disk, every volume's mount point otherwise.
    public var scanRoots: [String]?

    public init(volumeUUIDs: [String], fallbackID: String? = nil, shortName: String,
                isWatched: Bool, scanRoots: [String]? = nil) {
        self.volumeUUIDs = volumeUUIDs
        self.fallbackID = fallbackID
        self.shortName = shortName
        self.isWatched = isWatched
        self.scanRoots = scanRoots
    }

    /// A missing key is an older file: it gets the default (a disk is unwatched until chosen).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        volumeUUIDs = try c.decodeIfPresent([String].self, forKey: .volumeUUIDs) ?? []
        fallbackID = try c.decodeIfPresent(String.self, forKey: .fallbackID)
        shortName = try c.decodeIfPresent(String.self, forKey: .shortName) ?? ""
        isWatched = try c.decodeIfPresent(Bool.self, forKey: .isWatched) ?? false
        scanRoots = try c.decodeIfPresent([String].self, forKey: .scanRoots)
    }
}

public struct LowSpaceThresholds: Codable, Sendable, Equatable {
    public var warnFreePercent: Double = 15
    public var warnFreeBytes: UInt64 = 30_000_000_000
    public var criticalFreePercent: Double = 5
    public var criticalFreeBytes: UInt64 = 10_000_000_000
    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LowSpaceThresholds()
        warnFreePercent = try c.decodeIfPresent(Double.self, forKey: .warnFreePercent) ?? d.warnFreePercent
        warnFreeBytes = try c.decodeIfPresent(UInt64.self, forKey: .warnFreeBytes) ?? d.warnFreeBytes
        criticalFreePercent = try c.decodeIfPresent(Double.self, forKey: .criticalFreePercent) ?? d.criticalFreePercent
        criticalFreeBytes = try c.decodeIfPresent(UInt64.self, forKey: .criticalFreeBytes) ?? d.criticalFreeBytes
    }
}

/// Everything the person can set; the defaults are those of the plan (R1, R3, R5–R8).
/// Decoding tolerates missing keys at every level (a file written by an older version) by using
/// the defaults, and an unknown value of an enum; unknown keys are ignored.
public struct AppSettings: Codable, Sendable, Equatable {
    public var disks: [DiskSetting] = []
    public var showDisconnectedDisks = false
    /// How every disk's status item looks (R1b).
    public var statusItemStyle = StatusItemStyle()
    public var schedule: ScanSchedule = .daily
    public var onlyOnPower = true
    /// `--physical`: size on disk instead of logical size.
    public var physical = true
    /// Snapshots kept per scan root, 2…10.
    public var keepLastScans = 3 { didSet { keepLastScans = min(max(keepLastScans, 2), 10) } }
    /// Cleanup categories (disky target names) the Cleanup tab asks for; `dist` and `build` may hold sources.
    public var cleanupCategories: Set<String> = ["node_modules", "target", "pycache", "next", "venv", "gradle", "pytest"]
    public var thresholds = LowSpaceThresholds()
    public var growthAlertBytes: UInt64 = 10_000_000_000
    public var launchAtLogin = true
    /// Path chosen in Settings; nil = detect.
    public var diskyPath: String?
    /// Case sensitivity, kind and order of the Search tab.
    public var search = SearchPreferences()

    public init() {}

    private enum LegacyKey: String, CodingKey { case menuBarText }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        disks = try c.decodeIfPresent([DiskSetting].self, forKey: .disks) ?? d.disks
        showDisconnectedDisks = try c.decodeIfPresent(Bool.self, forKey: .showDisconnectedDisks) ?? d.showDisconnectedDisks
        if let style = (try? c.decodeIfPresent(StatusItemStyle.self, forKey: .statusItemStyle)) ?? nil {
            statusItemStyle = style
        } else if let old = try? decoder.container(keyedBy: LegacyKey.self),
                  let text = (try? old.decodeIfPresent(MenuBarText.self, forKey: .menuBarText)) ?? nil {
            statusItemStyle = StatusItemStyle.migrated(fromMenuBarText: text)
        } else {
            statusItemStyle = d.statusItemStyle
        }
        schedule = (try? c.decodeIfPresent(ScanSchedule.self, forKey: .schedule)) ?? d.schedule
        onlyOnPower = try c.decodeIfPresent(Bool.self, forKey: .onlyOnPower) ?? d.onlyOnPower
        physical = try c.decodeIfPresent(Bool.self, forKey: .physical) ?? d.physical
        keepLastScans = min(max(try c.decodeIfPresent(Int.self, forKey: .keepLastScans) ?? d.keepLastScans, 2), 10)
        cleanupCategories = try c.decodeIfPresent(Set<String>.self, forKey: .cleanupCategories) ?? d.cleanupCategories
        thresholds = try c.decodeIfPresent(LowSpaceThresholds.self, forKey: .thresholds) ?? d.thresholds
        growthAlertBytes = try c.decodeIfPresent(UInt64.self, forKey: .growthAlertBytes) ?? d.growthAlertBytes
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        diskyPath = try c.decodeIfPresent(String.self, forKey: .diskyPath)
        search = (try? c.decodeIfPresent(SearchPreferences.self, forKey: .search)) ?? nil ?? d.search
    }
}
