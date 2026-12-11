import Foundation
import Observation

/// Everything the model needs from the outside, so tests build it from fakes.
public struct AppEnvironment {
    public var catalog: any DiskCatalog
    public var runner: any DiskyProcessRunning
    public var store: SnapshotStore
    public var clock: any WallClock
    public var power: any PowerSource
    public var defaults: UserDefaults
    public var notifier: any Notifying
    public var loginItem: any LoginItemControlling
    public var home: URL
    /// The running app's bundle: where it is decides whether it may open at login.
    public var appURL: URL
    public var processEnvironment: [String: String]
    public var sleep: @Sendable (Duration) async throws -> Void
    public var retryDelay: Duration
    public var skipLoginItem: Bool
    /// Where moved folders go (R5b); tests use a folder of their own.
    public var trash: any VolumeTrash

    public init(catalog: any DiskCatalog, runner: any DiskyProcessRunning, store: SnapshotStore,
                clock: any WallClock, power: any PowerSource, defaults: UserDefaults,
                notifier: any Notifying, loginItem: any LoginItemControlling, home: URL, appURL: URL,
                processEnvironment: [String: String] = [:],
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                retryDelay: Duration = .seconds(2), skipLoginItem: Bool = false,
                trash: any VolumeTrash = SystemVolumeTrash()) {
        self.catalog = catalog
        self.runner = runner
        self.store = store
        self.clock = clock
        self.power = power
        self.defaults = defaults
        self.notifier = notifier
        self.loginItem = loginItem
        self.home = home
        self.appURL = appURL
        self.processEnvironment = processEnvironment
        self.sleep = sleep
        self.retryDelay = retryDelay
        self.skipLoginItem = skipLoginItem
        self.trash = trash
    }
}

public enum DiskyState: Equatable, Sendable {
    case locating
    case ready(DiskyBinary)
    case unavailable(DiskyError)
}

/// What the Overview shows about one scan root: its newest snapshot and the snapshot files.
public struct RootInfo: Equatable, Sendable {
    public var newest: SnapshotFile?
    /// The snapshot before the newest, for Growth.
    public var previous: SnapshotFile?
    public var stats: Stats?
    public var snapshotCount = 0
    public var snapshotBytes: UInt64 = 0
    /// Snapshots beyond the retention setting ("Review…", R6).
    public var oldCount = 0
    public var oldBytes: UInt64 = 0
}

/// The one model of the app: settings, the watched disks, scans, the low-space monitor and the
/// popover's selection. The status items and the SwiftUI views only read it and call its methods.
@MainActor
@Observable
public final class AppModel {
    public static let diskRefreshInterval: Duration = .seconds(10)
    public static let scheduleInterval: Duration = .seconds(1800)
    static let loginItemHandledKey = "loginItemHandled"
    /// The last low-space level per disk key, so a restart or a reconnect does not announce it again.
    static let lowSpaceLevelsKey = "lowSpaceLevels"

    public private(set) var settings: AppSettings
    /// Every disk ever seen, in the person's order (the menu-bar order); connected ones carry the live values.
    public private(set) var entries: [DiskEntry] = []
    public private(set) var levels: [String: LowSpaceLevel] = [:]
    public private(set) var diskyState: DiskyState = .locating
    /// Keyed by the root's path.
    public private(set) var rootInfo: [String: RootInfo] = [:]
    public private(set) var loginItemStatus: LoginItemStatus = .notRegistered
    public private(set) var loginItemError: String?
    public var selectedDiskKey: String?
    public var selectedTab: PopoverTab = .overview
    public let scans: ScanQueue
    /// The gate for every disky read of a snapshot and every snapshot deletion (R4).
    public let access: SnapshotAccess
    /// Tabs 2–6, the Review sheet, the Overview's scanned total.
    @ObservationIgnored public private(set) var tabs: TabsModel!

    @ObservationIgnored public weak var host: (any StatusItemHosting)?
    @ObservationIgnored public var openSettingsWindow: (@MainActor () -> Void)?

    @ObservationIgnored private let env: AppEnvironment
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private var monitor: LowSpaceMonitor
    @ObservationIgnored private var firstLaunch: Bool
    @ObservationIgnored private var statsCache: [URL: Stats] = [:]
    @ObservationIgnored private var lastFailure: [String: Date] = [:]
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    /// Disks with a published scan whose growth has not been checked yet (R10).
    @ObservationIgnored private var growthPending: Set<String> = []

    public init(env: AppEnvironment) {
        self.env = env
        settingsStore = SettingsStore(defaults: env.defaults)
        let saved = settingsStore.load()
        settings = saved ?? AppSettings()
        firstLaunch = saved == nil
        monitor = LowSpaceMonitor(levels: Self.savedLowSpaceLevels(env.defaults))
        scans = ScanQueue(store: env.store, clock: env.clock, retryDelay: env.retryDelay, sleep: env.sleep)
        access = SnapshotAccess(store: env.store)
        scans.clientProvider = { [unowned self] in self.makeClient() }
        scans.onFinished = { [unowned self] job, outcome in self.scanFinished(job, outcome) }
        tabs = TabsModel(
            queries: { [unowned self] in self.queries() }, access: access, store: env.store, clock: env.clock,
            keep: { [unowned self] in self.settings.keepLastScans },
            makeRemover: { [unowned self] targets in
                let clock = self.env.clock
                return Remover(check: RemovalCheck(targets: targets, maxSnapshotAge: CleanupModel.maxSnapshotAge),
                               trash: self.env.trash, clock: { clock.now() })
            },
            rescan: { [unowned self] key, roots in self.scans.enqueue(diskKey: key, roots: roots) },
            snapshotsChanged: { [unowned self] in await self.refreshRootInfo() })
    }

    // MARK: - Lifecycle

    public func start() {
        try? env.store.removePartials()
        refreshDisks()
        syncLoginItem()
        loops = [
            Task { [weak self] in
                await self?.locateDisky()
                await self?.checkSchedule()
            },
            repeating(Self.diskRefreshInterval) { $0.refreshDisks() },
            repeating(Self.scheduleInterval) { await $0.checkSchedule() },
        ]
    }

    /// Stops the timers and the running scan (its partial file is discarded), and waits for that.
    public func shutdown() async {
        loops.forEach { $0.cancel() }
        loops = []
        scans.cancelAll()
        await scans.waitUntilIdle()
    }

    private func repeating(_ interval: Duration, _ work: @escaping @MainActor (AppModel) async -> Void) -> Task<Void, Never> {
        Task { [weak self, sleep = env.sleep] in
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                guard let self else { return }
                await work(self)
            }
        }
    }

    /// After the Mac woke up: the disks and the schedule may have changed.
    public func handleWake() {
        refreshDisks()
        Task { await checkSchedule() }
    }

    // MARK: - Disks

    /// Re-reads the mounted disks (every 10 s, on wake, on mount and unmount). Observers see a change
    /// only when a value actually differs.
    public func refreshDisks() {
        let disks = env.catalog.disks()
        let home = env.home
        let first = firstLaunch && !disks.isEmpty
        let result = DiskMatcher.reconcile(settings.disks, with: disks) { disk in
            first && DiskMatcher.watchedAtFirstLaunch(disk, home: home)
        }
        if first { firstLaunch = false }
        if result.settings != settings.disks || first {
            settings.disks = result.settings
            settingsStore.save(settings)
        }
        let next = zip(result.settings, result.matched).map { DiskEntry(setting: $0, disk: $1) }
        if next != entries { entries = next }
        evaluateLowSpace()
    }

    /// Watched disks that are shown in the menu bar: connected, or any with "show disconnected".
    public var visibleEntries: [DiskEntry] {
        entries.filter { $0.setting.isWatched && ($0.isConnected || settings.showDisconnectedDisks) }
    }

    public var selectedEntry: DiskEntry? {
        let visible = visibleEntries
        return visible.first { $0.key == selectedDiskKey } ?? visible.first
    }

    public func scanRoots(for entry: DiskEntry) -> [URL] {
        DiskMatcher.scanRoots(for: entry, home: env.home)
    }

    /// Adds scan roots to a disk, refusing a root that is inside, equal to, or contains another root of
    /// the same disk (a file would be scanned and counted twice). Returns the refused ones with the
    /// root each conflicts with, for the person to read.
    @discardableResult
    public func addScanRoots(_ urls: [URL], to diskKey: String) -> [(root: URL, conflict: URL)] {
        guard let entry = entries.first(where: { $0.key == diskKey }) else { return [] }
        var roots = scanRoots(for: entry)
        var refused: [(root: URL, conflict: URL)] = []
        for url in urls {
            if let conflict = DiskMatcher.conflict(of: url, with: roots) {
                refused.append((url, conflict))
            } else {
                roots.append(url)
            }
        }
        if roots.count != scanRoots(for: entry).count {
            updateDisk(key: diskKey) { $0.scanRoots = roots.map(\.path) }
        }
        return refused
    }

    /// The enabled cleanup categories in a stable order.
    public var cleanupCategories: [String] {
        let order = ["node_modules", "target", "pycache", "next", "venv", "gradle", "pytest", "dist", "build"]
        let enabled = settings.cleanupCategories
        return order.filter(enabled.contains) + enabled.subtracting(order).sorted()
    }

    /// The disk, its scans or the categories may have changed: a Cleanup selection made before is dropped
    /// (also when no disk is selected any more).
    public func cleanupContextChanged() {
        if let entry = selectedEntry {
            tabs.cleanup.noteContext(context(for: entry), categories: cleanupCategories)
        } else {
            tabs.cleanup.noDiskSelected()
        }
    }

    public func select(diskKey: String) {
        selectedDiskKey = diskKey
    }

    /// A click on a notification, or on a status item.
    public func openDisk(key: String, tab: PopoverTab = .overview) {
        selectedDiskKey = key
        selectedTab = tab
        host?.revealPanel(diskKey: key)
    }

    // MARK: - Low space (R8)

    private static func savedLowSpaceLevels(_ defaults: UserDefaults) -> [String: LowSpaceLevel] {
        let raw = defaults.dictionary(forKey: lowSpaceLevelsKey) as? [String: Int] ?? [:]
        return raw.compactMapValues(LowSpaceLevel.init(rawValue:))
    }

    private func evaluateLowSpace() {
        let watched = entries.filter { $0.setting.isWatched }
        // A disk that is only disconnected keeps its level: back, and still low, it is not a new crossing.
        monitor.keep(only: Set(watched.map(\.key)))
        let connected = watched.filter(\.isConnected)
        for entry in connected {
            guard let disk = entry.disk,
                  let change = monitor.update(key: entry.key, total: disk.total, available: disk.available,
                                              thresholds: settings.thresholds),
                  change.isWorse
            else { continue }
            env.notifier.post(Self.lowSpaceNotification(entry: entry, disk: disk, level: change.level))
        }
        let remembered = monitor.remembered.mapValues(\.rawValue)
        if remembered != env.defaults.dictionary(forKey: Self.lowSpaceLevelsKey) as? [String: Int] {
            env.defaults.set(remembered, forKey: Self.lowSpaceLevelsKey)
        }
        let next = Dictionary(uniqueKeysWithValues: connected.map { ($0.key, monitor.level(for: $0.key)) })
        if next != levels { levels = next }
    }

    static func lowSpaceNotification(entry: DiskEntry, disk: DiskInfo, level: LowSpaceLevel) -> AppNotification {
        let free = DiskGlyph.freeText(disk.available)
        let used = DiskGlyph.percentUsed(total: disk.total, available: disk.available)
        let title = level == .critical
            ? String(localized: "\(disk.name) is almost full")
            : String(localized: "\(disk.name) is running low on space")
        return AppNotification(
            id: "lowspace.\(entry.key)", title: title,
            body: String(localized: "\(free) free, \(used)% used."), diskKey: entry.key)
    }

    // MARK: - disky

    public func locateDisky() async {
        diskyState = .locating
        switch await DiskyLocator.locate(saved: settings.diskyPath, environment: env.processEnvironment,
                                         runner: env.runner) {
        case .success(let binary): diskyState = .ready(binary)
        case .failure(let error): diskyState = .unavailable(error)
        }
        await refreshRootInfo()
    }

    /// "Detect again": forgets the chosen binary and looks for one.
    public func redetectDisky() {
        if settings.diskyPath != nil {
            updateSettings { $0.diskyPath = nil }
        } else {
            Task { await locateDisky() }
        }
    }

    func makeClient() -> DiskyClient? {
        guard case .ready(let binary) = diskyState else { return nil }
        return DiskyClient(binary: binary, runner: env.runner, physical: settings.physical)
    }

    // MARK: - Scans (R3)

    public func scanNow(_ entry: DiskEntry) {
        scans.enqueue(diskKey: entry.key, roots: scanRoots(for: entry))
    }

    public func cancelScans(of entry: DiskEntry) {
        scanRoots(for: entry).forEach { scans.cancel(root: $0) }
    }

    private func scanFinished(_ job: ScanJob, _ outcome: ScanOutcome) {
        switch outcome {
        case .published:
            lastFailure[job.root.path] = nil
            growthPending.insert(job.diskKey)
        case .failed: lastFailure[job.root.path] = env.clock.now()
        case .cancelled: break
        }
        // The growth check (R10) waits for the disk's last queued root.
        let diskDone = !scans.waiting.contains { $0.diskKey == job.diskKey }
        let checkGrowth = diskDone && growthPending.remove(job.diskKey) != nil
        Task {
            await refreshRootInfo(roots: [job.root])
            if checkGrowth { await growthAlert(diskKey: job.diskKey) }
        }
    }

    /// R10: one notification when the disk's scanned total grew by more than the threshold since the
    /// previous snapshots, naming the folder that grew most. A click opens that disk's Growth tab.
    func growthAlert(diskKey: String) async {
        guard settings.growthAlertBytes > 0, let entry = entries.first(where: { $0.key == diskKey }),
              let queries = queries() else { return }
        await refreshRootInfo(roots: scanRoots(for: entry))
        guard let result = try? await GrowthAlert.evaluate(context(for: entry), queries: queries,
                                                           threshold: settings.growthAlertBytes) else { return }
        env.notifier.post(Self.growthNotification(entry: entry, result: result))
    }

    static func growthNotification(entry: DiskEntry, result: GrowthAlertResult) -> AppNotification {
        func bytes(_ value: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: value, countStyle: .decimal)
        }
        let since = result.since.formatted(date: .abbreviated, time: .shortened)
        let name = entry.setting.shortName
        let body = result.folder.map {
            String(localized: "\(($0 as NSString).abbreviatingWithTildeInPath) +\(bytes(result.folderDelta))")
        } ?? String(localized: "The scanned folders of \(entry.name) grew.")
        return AppNotification(
            id: "growth.\(entry.key)", title: String(localized: "\(name): +\(bytes(result.diskDelta)) since \(since)"),
            body: body, diskKey: entry.key, tab: .growth)
    }

    /// The periodic scan (Off/Daily/Weekly): at launch, on wake, every 30 minutes. Roots whose newest
    /// snapshot is older than the interval are queued, only on the power adapter when so set.
    public func checkSchedule() async {
        guard settings.schedule != .off, case .ready = diskyState else { return }
        guard !settings.onlyOnPower || env.power.isOnACPower else { return }
        await refreshRootInfo()
        let now = env.clock.now()
        for entry in entries where entry.setting.isWatched && entry.isConnected {
            let due = scanRoots(for: entry).filter { root in
                ScheduleLogic.isDue(schedule: settings.schedule, lastScan: rootInfo[root.path]?.newest?.date,
                                    lastFailure: lastFailure[root.path], now: now)
            }
            scans.enqueue(diskKey: entry.key, roots: due)
        }
    }

    /// Reads the snapshot files (and, once per newest snapshot, `disky stats`) of the roots of every
    /// watched disk, or of `roots` only.
    public func refreshRootInfo(roots: [URL]? = nil) async {
        let roots = roots ?? entries.filter { $0.setting.isWatched }.flatMap { scanRoots(for: $0) }
        let client = makeClient()
        for root in roots {
            let listing = await access.listing(root: root, keep: settings.keepLastScans)
            let snapshots = listing.snapshots, old = listing.old
            var info = RootInfo(newest: snapshots.first, previous: snapshots.dropFirst().first, snapshotCount: snapshots.count,
                                snapshotBytes: snapshots.reduce(0) { $0 + $1.bytes },
                                oldCount: old.count, oldBytes: old.reduce(0) { $0 + $1.bytes })
            if let newest = snapshots.first {
                if let cached = statsCache[newest.url] {
                    info.stats = cached
                } else if let client, let stats = try? await access.read({ try await client.stats(newest.url) }) {
                    statsCache[newest.url] = stats
                    info.stats = stats
                }
            }
            if rootInfo[root.path] != info { rootInfo[root.path] = info }
        }
    }

    /// Opens the snapshot Review sheet (R6) for the disk's scan roots.
    public func reviewSnapshots(of entry: DiskEntry) async {
        await tabs.review.open(roots: scanRoots(for: entry))
    }

    // MARK: - What the tabs read

    func queries() -> (any SnapshotQuerying)? {
        makeClient().map { DiskySnapshotQueries(client: $0, access: access, physical: settings.physical) }
    }

    /// The disk's scan roots with their two newest snapshots and the foreign mount points inside
    /// each root (R3a); what every tab loads from.
    public func context(for entry: DiskEntry) -> DiskContext {
        let disks = entries.compactMap(\.disk)
        let roots = scanRoots(for: entry).map { root in
            let info = rootInfo[root.path]
            let excluding = entry.disk.map { foreignMountPrefixes(inside: root, of: $0, all: disks) } ?? []
            return RootSnapshots(root: root, newest: info?.newest, previous: info?.previous, excluding: excluding)
        }
        return DiskContext(diskKey: entry.key, diskName: entry.name, roots: roots, physical: settings.physical)
    }

    public var snapshotFolder: URL { env.store.base }

    public func snapshotFolderBytes() async -> UInt64 {
        await access.totalBytes()
    }

    // MARK: - Settings

    public func updateSettings(_ change: (inout AppSettings) -> Void) {
        let old = settings
        var new = old
        change(&new)
        guard new != old else { return }
        settings = new
        settingsStore.save(new)
        refreshDisks()
        if new.diskyPath != old.diskyPath {
            Task { await locateDisky() }
        } else if new.physical != old.physical || new.keepLastScans != old.keepLastScans || new.disks != old.disks {
            if new.physical != old.physical { statsCache = [:] }
            Task { await refreshRootInfo() }
        }
        if new.launchAtLogin != old.launchAtLogin { applyLoginItem(new.launchAtLogin) }
    }

    /// Moves a disk one place in the list (and so in the menu bar).
    public func moveDisk(key: String, by offset: Int) {
        updateSettings { s in
            guard let i = s.disks.firstIndex(where: { $0.key == key }) else { return }
            let j = i + offset
            guard s.disks.indices.contains(j) else { return }
            s.disks.swapAt(i, j)
        }
    }

    public func updateDisk(key: String, _ change: (inout DiskSetting) -> Void) {
        updateSettings { s in
            guard let i = s.disks.firstIndex(where: { $0.key == key }) else { return }
            change(&s.disks[i])
        }
    }

    // MARK: - Login item (R7)

    /// Registration is possible only from /Applications or ~/Applications; elsewhere Settings says why.
    public var loginItemIsEligible: Bool {
        !env.skipLoginItem && LoginItemPolicy.isEligible(appURL: env.appURL, home: env.home)
    }

    /// The app opens at login by default: it registers once at the first launch from an eligible
    /// place, and from then on follows the system (a login item removed in System Settings stays off).
    func syncLoginItem() {
        guard loginItemIsEligible else { return }
        let status = env.loginItem.status()
        loginItemStatus = status
        let handled = env.defaults.bool(forKey: Self.loginItemHandledKey)
        let enabled = status == .enabled || status == .requiresApproval
        if !handled, settings.launchAtLogin || enabled {
            // Not done yet (first launch, or the last register/unregister failed): the person's choice is applied again.
            applyLoginItem(settings.launchAtLogin)
        } else {
            let on = status == .enabled || status == .requiresApproval
            if on != settings.launchAtLogin {
                settings.launchAtLogin = on
                settingsStore.save(settings)
            }
        }
    }

    private func applyLoginItem(_ on: Bool) {
        guard loginItemIsEligible else { return }
        loginItemError = nil
        do {
            if on { try env.loginItem.register() } else { try env.loginItem.unregister() }
            // Handled only once it worked.
            env.defaults.set(true, forKey: Self.loginItemHandledKey)
        } catch {
            // A failed operation leaves nothing handled, whatever an earlier one did: the next launch tries again.
            env.defaults.removeObject(forKey: Self.loginItemHandledKey)
            loginItemError = error.localizedDescription
        }
        loginItemStatus = env.loginItem.status()
    }
}
