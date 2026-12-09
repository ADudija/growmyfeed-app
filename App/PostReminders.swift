import AppKit
import UserNotifications

/// Local "time to post" reminders. Clicking one copies the caption and opens the folder.
@MainActor
final class PostReminders: NSObject, UNUserNotificationCenterDelegate {
    static let shared = PostReminders()
    private weak var model: AppModel?

    func start(model: AppModel) {
        self.model = model
        UNUserNotificationCenter.current().delegate = self
    }

    private func requestID(_ draft: Draft) -> String { "post-\(draft.id)" }

    func add(_ draft: Draft, at date: Date) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Time to post"
            content.body = draft.title
            content.sound = .default
            content.userInfo = ["draftID": draft.id]
            let trigger: UNNotificationTrigger
            if date.timeIntervalSinceNow < 5 {
                // A time that has passed would never fire as a calendar trigger: remind in a moment instead.
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
            } else {
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
                trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            }
            center.add(UNNotificationRequest(identifier: "post-\(draft.id)", content: content, trigger: trigger))
        }
    }

    /// A plain notice, for example when a batch of posts is done.
    func notify(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.userInfo = ["batch": true]
            center.add(UNNotificationRequest(identifier: "batch-\(UUID().uuidString)", content: content,
                                             trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
        }
    }

    func remove(_ draft: Draft) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [requestID(draft)])
        center.removeDeliveredNotifications(withIdentifiers: [requestID(draft)])
    }

    /// True when the user turned notifications off for GrowMyFeed (asked, and said no).
    static func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let id = info["draftID"] as? String
        let batch = info["batch"] as? Bool ?? false
        await MainActor.run {
            if batch { model?.screen = .swipe; NSApp.activate() } else { model?.openReminder(id) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .sound] }
}
