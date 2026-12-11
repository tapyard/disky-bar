import DiskyKit
import Foundation

extension AppEnvironment {
    /// The composition root: the only place the real services are built.
    @MainActor
    static func live(launch: LaunchOptions, notifier: any Notifying) -> AppEnvironment {
        AppEnvironment(
            catalog: SystemDiskCatalog(),
            runner: SystemProcessRunner(),
            store: launch.storePath.map { SnapshotStore(base: URL(fileURLWithPath: $0, isDirectory: true)) } ?? SnapshotStore(),
            clock: SystemClock(),
            power: SystemPowerSource(),
            defaults: launch.defaultsSuite.flatMap { UserDefaults(suiteName: $0) } ?? .standard,
            notifier: notifier,
            loginItem: MainAppLoginItem(),
            home: FileManager.default.homeDirectoryForCurrentUser,
            appURL: Bundle.main.bundleURL,
            processEnvironment: ProcessInfo.processInfo.environment,
            skipLoginItem: launch.skipLoginItem)
    }
}
