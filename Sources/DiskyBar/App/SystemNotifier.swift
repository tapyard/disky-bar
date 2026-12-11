import DiskyKit
import Foundation
import UserNotifications

/// `Notifying` through `UNUserNotificationCenter`. Nothing touches the center until the first
/// notification or `activate()`, and the permission is asked only when there is something to say.
@MainActor
final class SystemNotifier: NSObject, Notifying, UNUserNotificationCenterDelegate {
    private nonisolated static let diskKey = "diskKey"
    private nonisolated static let tabKey = "tab"
    /// A click on a notification: opens that disk's popover, on the notification's tab.
    var onOpen: (@MainActor (String, PopoverTab) -> Void)?
    private var attached: UNUserNotificationCenter?

    private var center: UNUserNotificationCenter {
        if let attached { return attached }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        attached = center
        return center
    }

    /// Attaches the delegate so a click on an earlier notification reaches `onOpen`.
    func activate() { _ = center }

    func post(_ notification: AppNotification) {
        let center = center
        Task {
            let settings = await center.notificationSettings()
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: break
            case .notDetermined:
                guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            default: return
            }
            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            if let key = notification.diskKey {
                content.userInfo = [Self.diskKey: key, Self.tabKey: (notification.tab ?? .overview).rawValue]
            }
            try? await center.add(UNNotificationRequest(identifier: notification.id, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let key = response.notification.request.content.userInfo[Self.diskKey] as? String else { return }
        let tab = (response.notification.request.content.userInfo[Self.tabKey] as? String).flatMap(PopoverTab.init(rawValue:)) ?? .overview
        await MainActor.run { onOpen?(key, tab) }
    }
}
