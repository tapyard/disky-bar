import Foundation
import Testing
@testable import DiskyKit

@MainActor
final class ModelRig {
    let scratch: TestDirectory
    let suite = "diskybar-test-\(UUID().uuidString)"
    let catalog: FakeCatalog
    let clock = FixedClock()
    let power = FakePower()
    let notifier = RecordingNotifier()
    let loginItem = FakeLoginItem()
    let runner: ScriptedRunner
    var home = Mac.home
    var appURL = URL(fileURLWithPath: "/Applications/DiskyBar.app")
    var skipLoginItem = false

    init(volumes: [VolumeInfo] = Mac.volumes, runner: ScriptedRunner = ScriptedRunner()) throws {
        scratch = try TestDirectory()
        catalog = FakeCatalog(volumes)
        self.runner = runner
    }

    deinit {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        scratch.remove()
    }

    var store: SnapshotStore { SnapshotStore(base: scratch.url.appending(path: "snapshots")) }

    func model() -> AppModel {
        AppModel(env: AppEnvironment(
            catalog: catalog, runner: runner, store: store, clock: clock, power: power,
            defaults: UserDefaults(suiteName: suite)!, notifier: notifier, loginItem: loginItem,
            home: home, appURL: appURL, processEnvironment: ["HOME": "/Users/me"],
            sleep: { _ in }, skipLoginItem: skipLoginItem))
    }

    /// A finished scan of `root`, `age` seconds old.
    func seedSnapshot(root: URL, age: TimeInterval) throws {
        let partial = try store.partialSnapshotURL(root: root)
        FileManager.default.createFile(atPath: partial.path, contents: Data("duckdb".utf8))
        _ = try store.publish(partial: partial, root: root, scannedAt: clock.now().addingTimeInterval(-age))
    }
}

@MainActor
@Suite struct AppModelTests {
    let gb = Mac.gb
    let en = Locale(identifier: "en_US")

    @Test func firstLaunchWatchesTheStartupDiskAndTheSSDAndSavesIt() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.refreshDisks()
        #expect(model.entries.map(\.setting.shortName) == ["HD", "SSD", "BACK"])
        #expect(model.visibleEntries.map(\.setting.shortName) == ["HD", "SSD"])
        let reopened = rig.model()
        #expect(reopened.settings == model.settings, "saved at once")
        reopened.refreshDisks()
        #expect(reopened.visibleEntries.map(\.key) == model.visibleEntries.map(\.key), "no first-launch rule the second time")
    }

    @Test func aDiskTheSecondLaunchSeesForTheFirstTimeStartsOff() throws {
        let rig = try ModelRig(volumes: Array(Mac.volumes.prefix(2)))
        rig.model().refreshDisks()
        rig.catalog.set(Mac.volumes)
        let model = rig.model()
        model.refreshDisks()
        #expect(model.entries.count == 3 && model.visibleEntries.map(\.setting.shortName) == ["HD"],
                "the SSD and Backup are new to this launch: listed, off")
    }

    @Test func settingsSurviveARestart() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.refreshDisks()
        model.updateSettings { $0.statusItemStyle.select(.wide); $0.schedule = .weekly; $0.keepLastScans = 5 }
        let ssd = Mac.entry("SSD", in: model.entries)
        model.updateDisk(key: ssd.key) { $0.shortName = "FAST"; $0.scanRoots = ["/Volumes/External"] }
        model.moveDisk(key: ssd.key, by: -1)
        let again = rig.model()
        #expect(again.settings == model.settings)
        again.refreshDisks()
        #expect(again.visibleEntries.map(\.setting.shortName) == ["FAST", "HD"], "the list order is the menu-bar order")
        #expect(again.scanRoots(for: again.visibleEntries[0]).map(\.path) == ["/Volumes/External"])
    }

    @Test func theTenSecondRefreshRedrawsOnlyWhatChanged() throws {
        let rig = try ModelRig()
        let model = rig.model()
        var tracker = GlyphTracker()
        func redraw() -> [String] {
            model.refreshDisks()
            let contents = Dictionary(uniqueKeysWithValues: model.visibleEntries.map {
                ($0.key, DiskGlyph.content(for: $0, level: model.levels[$0.key] ?? .ok, style: model.settings.statusItemStyle,
                                           scale: 2, locale: en))
            })
            return tracker.changed(contents)
        }
        #expect(redraw().count == 2)
        #expect(redraw().isEmpty, "nothing moved")
        rig.catalog.update { v in v[0] = Mac.volume("/", "Macintosh HD", disk: "disk3", available: 545 * Mac.gb + 1000, internal: true, startup: true) }
        #expect(redraw().isEmpty, "a few KB move neither the text nor a pixel")
        rig.catalog.update { v in
            v[0] = Mac.volume("/", "Macintosh HD", disk: "disk3", available: 520 * Mac.gb, internal: true, startup: true)
            v[1] = Mac.volume("/System/Volumes/Data", "Macintosh HD - Data", disk: "disk3", available: 520 * Mac.gb,
                              internal: true, browsable: false, startup: true)
        }
        let hd = Mac.entry("HD", in: model.entries).key
        #expect(redraw() == [hd], "25 GB: the text and the bar change, the SSD's item is not redrawn")
    }

    @Test func aDiskGoingLowNotifiesOnceAndTintsItsBar() throws {
        let rig = try ModelRig()
        let model = rig.model()
        func setHDFree(_ free: UInt64) {
            rig.catalog.update { v in
                v[0] = Mac.volume("/", "Macintosh HD", disk: "disk3", available: free, internal: true, startup: true)
                v[1] = Mac.volume("/System/Volumes/Data", "Macintosh HD - Data", disk: "disk3", available: free,
                                  internal: true, browsable: false, startup: true)
            }
            model.refreshDisks()
        }
        model.refreshDisks()
        let hd = Mac.entry("HD", in: model.entries).key
        #expect(rig.notifier.posted.isEmpty && model.levels[hd] == .ok)
        setHDFree(140 * gb)
        #expect(rig.notifier.posted.count == 1 && model.levels[hd] == .warning)
        #expect(rig.notifier.posted[0].diskKey == hd && rig.notifier.posted[0].id == "lowspace.\(hd)")
        setHDFree(130 * gb)
        setHDFree(155 * gb)
        #expect(rig.notifier.posted.count == 1 && model.levels[hd] == .warning, "once, and 155 GB is inside the hysteresis band")
        setHDFree(40 * gb)
        #expect(rig.notifier.posted.count == 2 && model.levels[hd] == .critical)
        setHDFree(400 * gb)
        #expect(model.levels[hd] == .ok && rig.notifier.posted.count == 2)
    }

    @Test func anUnwatchedDiskDoesNotNotify() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.refreshDisks()
        rig.catalog.update { v in v[5] = Mac.volume("/Volumes/Backup", "Backup", disk: "disk8", format: "hfs", total: 500 * Mac.gb, available: 5 * Mac.gb) }
        model.refreshDisks()
        #expect(rig.notifier.posted.isEmpty, "Backup is listed but off")
    }

    // MARK: - low space across disconnects and restarts (R8)

    func setSSDFree(_ rig: ModelRig, _ free: UInt64?) {
        rig.catalog.set(Mac.volumes.filter { $0.wholeDisk != "disk7" || free != nil }.map { v in
            guard v.wholeDisk == "disk7", let free else { return v }
            return Mac.volume(v.mountPoint.path, v.name, disk: "disk7", total: 2000 * Mac.gb, available: free, browsable: v.isBrowsable)
        })
    }

    @Test func aDiskThatComesBackStillLowIsNotAnnouncedAgain() throws {
        let rig = try ModelRig()
        let model = rig.model()
        setSSDFree(rig, 500 * gb)
        model.refreshDisks()
        setSSDFree(rig, 100 * gb)  // 5 %: warning
        model.refreshDisks()
        #expect(rig.notifier.posted.count == 1)
        setSSDFree(rig, nil)
        model.refreshDisks()
        let ssd = Mac.entry("SSD", in: model.entries)
        #expect(!ssd.isConnected && model.levels[ssd.key] == nil)
        setSSDFree(rig, 100 * gb)
        model.refreshDisks()
        #expect(rig.notifier.posted.count == 1 && model.levels[ssd.key] == .warning, "back and still low: no new crossing")
        setSSDFree(rig, 800 * gb)
        model.refreshDisks()
        setSSDFree(rig, nil)
        model.refreshDisks()
        setSSDFree(rig, 100 * gb)
        model.refreshDisks()
        #expect(rig.notifier.posted.count == 2, "it recovered while connected, then crossed again")
    }

    @Test func aDiskThatWasAlreadyLowAtTheLastRunIsNotAnnouncedAtLaunch() throws {
        let rig = try ModelRig()
        setSSDFree(rig, 100 * gb)
        let first = rig.model()
        first.refreshDisks()
        #expect(rig.notifier.posted.count == 1, "new to the monitor: announced once")
        let second = rig.model()
        second.refreshDisks()
        #expect(rig.notifier.posted.count == 1, "same low state after a relaunch")
        #expect(second.levels[Mac.entry("SSD", in: second.entries).key] == .warning)
        setSSDFree(rig, 800 * gb)
        second.refreshDisks()
        let third = rig.model()
        third.refreshDisks()
        setSSDFree(rig, 100 * gb)
        third.refreshDisks()
        #expect(rig.notifier.posted.count == 2, "recovered, then a new crossing")
    }

    @Test func aDiskTurnedOffForgetsItsLevel() throws {
        let rig = try ModelRig()
        setSSDFree(rig, 100 * gb)
        let model = rig.model()
        model.refreshDisks()
        let key = Mac.entry("SSD", in: model.entries).key
        model.updateDisk(key: key) { $0.isWatched = false }
        model.updateDisk(key: key) { $0.isWatched = true }
        #expect(rig.notifier.posted.count == 2, "watched again: it is a new start")
    }

    // MARK: - schedule

    @Test func dueRootsAreQueuedAtLaunchAndAFreshOneIsNot() async throws {
        let gate = Gate()
        let rig = try ModelRig(runner: .gated(gate))
        let model = rig.model()
        model.refreshDisks()
        try rig.seedSnapshot(root: Mac.home, age: 3600)  // HD's root: one hour old
        await model.locateDisky()
        #expect(model.diskyState == .ready(DiskyBinary(url: URL(fileURLWithPath: "/Users/me/.cargo/bin/disky"), version: "0.11.0")))
        await model.checkSchedule()
        #expect(await eventually { model.scans.running != nil })
        let queued = (model.scans.running.map { [$0] } ?? []) + model.scans.waiting
        #expect(Set(queued.map(\.root.path)) == ["/Users/me/scratch", "/Users/me/dev", "/Volumes/External"])
        await model.shutdown()
    }

    @Test func aDaysOldSnapshotIsDueAgainButNotBeforeAndWeeklyWaitsLonger() async throws {
        let gate = Gate()
        let rig = try ModelRig(runner: .gated(gate))
        let model = rig.model()
        model.refreshDisks()
        for root in ["/Users/me", "/Users/me/scratch", "/Users/me/dev", "/Volumes/External"] {
            try rig.seedSnapshot(root: URL(fileURLWithPath: root), age: 25 * 3600)
        }
        await model.locateDisky()
        model.updateSettings { $0.schedule = .weekly }
        await model.checkSchedule()
        #expect(!model.scans.isBusy, "25 h is not a week")
        model.updateSettings { $0.schedule = .daily }
        await model.checkSchedule()
        #expect(await eventually { model.scans.running != nil })
        #expect(model.scans.waiting.count == 3, "all four roots of the two watched disks")
        await model.shutdown()
    }

    @Test func onBatteryTheScheduleWaitsAndOtherwiseItRuns() async throws {
        let rig = try ModelRig(runner: .gated(Gate()))
        let model = rig.model()
        model.refreshDisks()
        await model.locateDisky()
        rig.power.set(false)
        await model.checkSchedule()
        #expect(!model.scans.isBusy)
        model.updateSettings { $0.onlyOnPower = false }
        await model.checkSchedule()
        #expect(model.scans.isBusy, "the setting allows battery")
        await model.shutdown()
        rig.power.set(true)
        model.updateSettings { $0.onlyOnPower = true }
        await model.checkSchedule()
        #expect(model.scans.isBusy)
        await model.shutdown()
    }

    @Test func scheduleOffAndMissingDiskyScanNothing() async throws {
        let rig = try ModelRig(runner: .gated(Gate()))
        let model = rig.model()
        model.refreshDisks()
        await model.checkSchedule()
        #expect(!model.scans.isBusy, "disky is not located yet")
        await model.locateDisky()
        model.updateSettings { $0.schedule = .off }
        await model.checkSchedule()
        #expect(!model.scans.isBusy)
    }

    @Test func aFailedRootIsNotRetriedAtOnce() async throws {
        let runner = ScriptedRunner { _, _, _ in 3 }
        let rig = try ModelRig(volumes: Array(Mac.volumes.prefix(2)), runner: runner)  // the startup disk only
        let model = rig.model()
        model.refreshDisks()
        await model.locateDisky()
        await model.checkSchedule()
        await model.scans.waitUntilIdle()
        #expect(runner.scannedRoots == ["/Users/me"])
        await model.checkSchedule()
        #expect(!model.scans.isBusy, "the failure holds it back for an hour")
        rig.clock.advance(3601)
        await model.checkSchedule()
        await model.scans.waitUntilIdle()
        #expect(runner.scannedRoots.count == 2)
    }

    @Test func aFinishedScanShowsUpAsTheRootsNewestSnapshot() async throws {
        let rig = try ModelRig(volumes: Array(Mac.volumes.prefix(2)), runner: ScriptedRunner(stats: try DiskyFixture.data("stats.json")))
        let model = rig.model()
        model.refreshDisks()
        await model.locateDisky()
        let hd = Mac.entry("HD", in: model.entries)
        #expect(model.rootInfo[Mac.home.path]?.newest == nil)
        model.scanNow(hd)
        await model.scans.waitUntilIdle()
        #expect(await eventually { model.rootInfo[Mac.home.path]?.newest != nil })
        let info = try #require(model.rootInfo[Mac.home.path])
        #expect(info.snapshotCount == 1 && info.stats?.files == 6 && info.oldCount == 0)
    }

    // MARK: - login item

    @Test func theLoginItemIsRegisteredOnceFromApplicationsAndThenFollowsTheSystem() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.refreshDisks()
        model.syncLoginItem()
        #expect(rig.loginItem.calls == ["status", "register", "status"] && model.settings.launchAtLogin)
        // The person removes it in System Settings; the next launch does not register again.
        rig.loginItem.set(.notRegistered)
        let next = rig.model()
        next.syncLoginItem()
        #expect(!rig.loginItem.calls.dropFirst(3).contains("register") && !next.settings.launchAtLogin)
    }

    @Test func aFailedRegistrationIsTriedAgainAtTheNextLaunch() throws {
        let rig = try ModelRig()
        rig.loginItem.failRegistration(true)
        let model = rig.model()
        model.syncLoginItem()
        #expect(rig.loginItem.calls.filter { $0 == "register" }.count == 1 && model.loginItemError != nil)
        #expect(model.settings.launchAtLogin, "the preference stays on")
        rig.loginItem.failRegistration(false)
        let next = rig.model()
        next.syncLoginItem()
        #expect(rig.loginItem.calls.filter { $0 == "register" }.count == 2 && next.loginItemStatus == .enabled && next.loginItemError == nil)
        let third = rig.model()
        third.syncLoginItem()
        #expect(rig.loginItem.calls.filter { $0 == "register" }.count == 2, "handled now")
    }

    @Test func aRegistrationThatFailsAfterAnEarlierSuccessIsRetriedAtTheNextLaunch() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.syncLoginItem()                                 // register: ok
        model.updateSettings { $0.launchAtLogin = false }     // unregister: ok
        rig.loginItem.failRegistration(true)
        model.updateSettings { $0.launchAtLogin = true }      // register: fails
        #expect(rig.loginItem.calls.filter { $0 == "register" }.count == 2 && model.loginItemError != nil)
        rig.loginItem.failRegistration(false)
        let next = rig.model()
        next.syncLoginItem()
        #expect(rig.loginItem.calls.filter { $0 == "register" }.count == 3, "retried, not skipped")
        #expect(next.settings.launchAtLogin && next.loginItemStatus == .enabled)
        let third = rig.model()
        third.syncLoginItem()
        #expect(rig.loginItem.calls.filter { $0 == "register" }.count == 3, "handled now")
    }

    @Test func anUnregistrationThatFailedIsRetriedAndTheChoiceStaysOff() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.syncLoginItem()
        rig.loginItem.failUnregistration(true)
        model.updateSettings { $0.launchAtLogin = false }
        #expect(model.loginItemStatus == .enabled)
        rig.loginItem.failUnregistration(false)
        let next = rig.model()
        next.syncLoginItem()
        #expect(rig.loginItem.calls.filter { $0 == "unregister" }.count == 2 && !next.settings.launchAtLogin)
        #expect(next.loginItemStatus == .notRegistered, "the person's off is not turned back on")
    }

    @Test func aFailedRegistrationIsNotRetriedFromABuildFolderOrWithTheSkipHook() throws {
        let rig = try ModelRig()
        rig.loginItem.failRegistration(true)
        rig.skipLoginItem = true
        rig.model().syncLoginItem()
        rig.skipLoginItem = false
        rig.appURL = rig.scratch.url.appending(path: "DiskyBar.app")
        rig.model().syncLoginItem()
        #expect(rig.loginItem.calls.isEmpty)
    }

    @Test func fromABuildFolderTheLoginItemIsNeverTouched() throws {
        let rig = try ModelRig()
        rig.appURL = rig.scratch.url.appending(path: "DiskyBar.app")
        let model = rig.model()
        #expect(!model.loginItemIsEligible)
        model.syncLoginItem()
        model.updateSettings { $0.launchAtLogin = false }
        model.updateSettings { $0.launchAtLogin = true }
        #expect(rig.loginItem.calls.isEmpty)
        #expect(model.settings.launchAtLogin, "the preference stays for the day it is installed")
    }

    @Test func theSkipHookNeverTouchesTheLoginItem() throws {
        let rig = try ModelRig()
        rig.skipLoginItem = true
        let model = rig.model()
        model.syncLoginItem()
        model.updateSettings { $0.launchAtLogin = false }
        #expect(rig.loginItem.calls.isEmpty)
    }

    @Test func switchingItOffUnregisters() throws {
        let rig = try ModelRig()
        let model = rig.model()
        model.syncLoginItem()
        model.updateSettings { $0.launchAtLogin = false }
        #expect(rig.loginItem.calls.contains("unregister") && model.loginItemStatus == .notRegistered)
    }

    @Test func eligiblePlacesAreApplicationsAndUserApplications() {
        let home = Mac.home
        #expect(LoginItemPolicy.isEligible(appURL: URL(fileURLWithPath: "/Applications/DiskyBar.app"), home: home))
        #expect(LoginItemPolicy.isEligible(appURL: URL(fileURLWithPath: "/Users/me/Applications/DiskyBar.app"), home: home))
        #expect(!LoginItemPolicy.isEligible(appURL: URL(fileURLWithPath: "/Users/me/dev/disky-bar/tmp/app/DiskyBar.app"), home: home))
        #expect(!LoginItemPolicy.isEligible(appURL: URL(fileURLWithPath: "/Applications/../tmp/DiskyBar.app"), home: home))
    }

    @Test func aSymlinkInApplicationsPointingIntoABuildFolderIsNotEligible() throws {
        let scratch = try TestDirectory()
        defer { scratch.remove() }
        let fm = FileManager.default
        let apps = scratch.url.appending(path: "Applications")
        let build = scratch.url.appending(path: "build/DiskyBar.app")
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        try fm.createDirectory(at: build, withIntermediateDirectories: true)
        try fm.createDirectory(at: apps.appending(path: "Real.app"), withIntermediateDirectories: true)
        let link = apps.appending(path: "DiskyBar.app")
        try fm.createSymbolicLink(at: link, withDestinationURL: build)
        #expect(!LoginItemPolicy.isEligible(appURL: link, home: scratch.url), "the link resolves to the build folder")
        #expect(LoginItemPolicy.isEligible(appURL: apps.appending(path: "Real.app"), home: scratch.url))
    }

    @Test func settingsStoreIgnoresGarbage() {
        let suite = "diskybar-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: SettingsStore.key)
        #expect(SettingsStore(defaults: defaults).load() == nil)
        var s = AppSettings()
        s.statusItemStyle.select(.vorssaint)
        SettingsStore(defaults: defaults).save(s)
        #expect(SettingsStore(defaults: defaults).load() == s)
    }

    @Test func launchOptionsReadTheDebugHooksOnlyInDebug() {
        let options = LaunchOptions(environment: [
            "DISKYBAR_DEFAULTS_SUITE": "x", "DISKYBAR_STORE": "/s", "DISKYBAR_TEST_OPEN_POPOVER": "2", "DISKYBAR_SKIP_LOGIN_ITEM": "1",
        ])
        #if DEBUG
        #expect(options == LaunchOptions(defaultsSuite: "x", storePath: "/s", openPopoverItem: 2, skipLoginItem: true))
        #else
        #expect(options == LaunchOptions())
        #endif
    }
}
