import AppKit
import DiskyKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let launch = LaunchOptions(environment: ProcessInfo.processInfo.environment)
    private let notifier = SystemNotifier()
    private let model: AppModel
    private let settingsWindow: SettingsWindowController
    private var controller: StatusItemsController?
    private var observers: [NSObjectProtocol] = []

    override init() {
        model = AppModel(env: .live(launch: launch, notifier: notifier))
        settingsWindow = SettingsWindowController(model: model)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = StatusItemsController(model: model)
        self.controller = controller
        model.host = controller
        model.openSettingsWindow = { [settingsWindow] in settingsWindow.show() }
        notifier.onOpen = { [model] key, tab in model.openDisk(key: key, tab: tab) }
        notifier.activate()
        observeSystem()
        model.start()
        if let n = launch.openPopoverItem {
            Task { [model] in
                try? await Task.sleep(for: LaunchOptions.openPopoverDelay)
                let keys = model.visibleEntries.map(\.key)
                guard keys.indices.contains(n - 1) else { return }
                controller.revealPanel(diskKey: keys[n - 1])
            }
        }
    }

    /// Wake, mount and unmount: the free space and the disks change, so the 10 s timer is not waited for.
    private func observeSystem() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [model] _ in
            MainActor.assumeIsolated { model.handleWake() }
        })
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [model] _ in
                MainActor.assumeIsolated { model.refreshDisks() }
            })
        }
    }

    /// A running scan is cancelled (its partial file is discarded) before the app exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { [model] in
            await model.shutdown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
enum DiskyBarMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
