//
//  MinisTerminalNotifier.swift
//  MinisApp
//
//  `minis-notify` from the shell: a notification the user sees whatever screen
//  they are on.
//
//  A command that finishes long after the terminal was closed is the reason
//  this exists — a build, a download, a test suite. The notification is
//  best-effort by nature: iOS may not have granted permission, and a helper
//  cannot make that happen on the user's behalf. What it can do is never lie
//  about it, which is why the request is made only when the app has already
//  been authorised and is silent otherwise.
//

import Foundation
import UserNotifications

enum MinisTerminalNotifier {
    /// Prefix that keeps these out of the queue of anything else the app
    /// schedules, so replacing one never disturbs a job reminder.
    static let identifierPrefix = "minis-terminal-notify-"

    /// Whether the user has already allowed notifications. A helper's
    /// notification is never the place to ask: the app asks through its own
    /// onboarding, and a surprise prompt from a shell command reads as a bug.
    static func authorizationStatus(completion: @escaping (UNAuthorizationStatus) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            completion(settings.authorizationStatus)
        }
    }

    static func post(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title.isEmpty ? "Minis" : title
            content.body = body
            content.sound = .default
            // No trigger: delivered now, without a pending request to clean up.
            let request = UNNotificationRequest(
                identifier: identifierPrefix + UUID().uuidString,
                content: content,
                trigger: nil)
            center.add(request, withCompletionHandler: nil)
        }
    }
}
