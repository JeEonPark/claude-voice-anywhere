import Foundation
import UserNotifications
import os

/// Thin wrapper around UNUserNotificationCenter for local banners.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let log = Logger(subsystem: "local.ClaudeVoiceAnywhere", category: "notify")
    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    func setUp() {
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [log] granted, error in
            if let error {
                log.error("Notification authorization error: \(error.localizedDescription, privacy: .public)")
            } else {
                log.notice("Notification authorization granted: \(granted)")
            }
        }
    }

    /// Posts a banner. Reusing `identifier` replaces an earlier banner of the
    /// same kind instead of stacking duplicates.
    func post(title: String, body: String, identifier: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        center.add(request) { [log] error in
            if let error {
                log.error("Could not post notification: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // Show banners even though a menu-bar app counts as "frontmost".
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
