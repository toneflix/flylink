import UserNotifications

/// Local notifications for what arrives while the user is elsewhere, and their taps.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// The user tapped a notification about this file or link.
    var onOpen: ((URL) -> Void)?

    private let center = UNUserNotificationCenter.current()
    private static let urlKey = "url"

    override init() {
        super.init()
        center.delegate = self
    }

    func askPermission() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// A file arrived or a link came in.
    func received(_ activity: Activity) {
        let content = UNMutableNotificationContent()
        content.title = activity.title
        content.body = activity.detail
        content.sound = .default

        switch activity.kind {
        case .received(let url), .link(let url): content.userInfo = [Self.urlKey: url.absoluteString]
        default: break
        }

        center.add(UNNotificationRequest(identifier: activity.id.uuidString, content: content, trigger: nil))
    }

    /// Someone nearby wants to FlyyDrop.
    func ask(_ ask: FlyyDropAsk) {
        let content = UNMutableNotificationContent()
        content.title = "\(ask.deviceName) wants to FlyyDrop"
        content.body = ask.summary
        content.sound = .default

        center.add(UNNotificationRequest(identifier: "flyydrop.\(ask.id)", content: content, trigger: nil))
    }

    func withdrawAsk(_ id: String) {
        center.removeDeliveredNotifications(withIdentifiers: ["flyydrop.\(id)"])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // In the app, Recent and the request sheet already show it.
        completionHandler([])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let text = response.notification.request.content.userInfo[Self.urlKey] as? String, let url = URL(string: text) {
            onOpen?(url)
        }
        completionHandler()
    }
}
