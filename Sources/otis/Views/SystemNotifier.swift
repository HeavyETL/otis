import Foundation
import UserNotifications

enum SystemNotice: Equatable {
    case injectionBlocked
    case injectionFailed
    case microphoneDisconnected(name: String)
    case microphoneLidClosed(name: String)
    case microphoneSilent(name: String)

    var title: String {
        switch self {
        case .injectionBlocked: "Secure Input blocked dictation"
        case .injectionFailed: "Dictation could not be fully inserted"
        case .microphoneDisconnected(let name): "\(name) disconnected"
        case .microphoneLidClosed(let name): "\(name) is off"
        case .microphoneSilent(let name): "No audio from \(name)"
        }
    }

    var body: String {
        switch self {
        case .injectionBlocked:
            "Leave the password field or disable Secure Keyboard Entry, "
                + "then try again."
        case .injectionFailed:
            "Check the text in the target app before trying again."
        case .microphoneDisconnected:
            "Reconnect or switch mics."
        case .microphoneLidClosed:
            "The lid is closed. Open the lid or choose another microphone."
        case .microphoneSilent:
            "The microphone is sending silence. Check that it is connected "
                + "and not muted, or choose another microphone."
        }
    }

    /// One identifier per kind, so repeated presses replace the banner
    /// instead of stacking copies in Notification Center.
    var identifier: String {
        switch self {
        case .injectionBlocked: "injection-blocked"
        case .injectionFailed: "injection-failed"
        case .microphoneDisconnected: "microphone-disconnected"
        case .microphoneLidClosed: "microphone-lid-closed"
        case .microphoneSilent: "microphone-silent"
        }
    }

    var categoryIdentifier: String {
        switch self {
        case .microphoneDisconnected: SystemNotifier.microphoneCategory
        case .injectionBlocked, .injectionFailed, .microphoneLidClosed,
             .microphoneSilent: ""
        }
    }
}

enum SystemNotifier {
    static let microphoneCategory = "microphone-disconnected"
    private static let switchToDefaultAction = "switch-to-system-default"

    /// UNUserNotificationCenter traps outside an app bundle, which
    /// `swift run` and the test runner lack.
    private static let isAvailable = Bundle.main.bundleURL.pathExtension
        == "app"

    /// The center holds its delegate weakly.
    private static let responder = Responder()

    /// Installs the action handler. Call once the handler's owner exists:
    /// a click on an earlier banner is delivered as soon as a delegate is
    /// set.
    static func observeSwitchToSystemDefault(
        _ handler: @escaping @MainActor () -> Void
    ) {
        guard isAvailable else { return }
        responder.onSwitchToSystemDefault = handler
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: microphoneCategory,
                actions: [
                    UNNotificationAction(
                        identifier: switchToDefaultAction,
                        title: "Switch to System Default"
                    ),
                ],
                intentIdentifiers: []
            ),
        ])
        center.delegate = responder
    }

    /// Authorization is requested on the first notice rather than at
    /// launch, so users who never hit a failure never see the prompt.
    static func post(_ notice: SystemNotice) {
        guard isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.categoryIdentifier = notice.categoryIdentifier
        let request = UNNotificationRequest(
            identifier: notice.identifier,
            content: content,
            trigger: nil
        )
        center.requestAuthorization(options: [.alert]) { granted, error in
            if let error {
                Log.error(.ui, "notification authorization failed: \(error)")
            }
            guard granted else { return }
            center.add(request) { error in
                if let error {
                    Log.error(.ui, "notification failed: \(error)")
                }
            }
        }
    }

    private final class Responder: NSObject, UNUserNotificationCenterDelegate {
        var onSwitchToSystemDefault: (@MainActor () -> Void)?

        /// Without this, macOS drops banners while Otis counts as the
        /// frontmost app (menu open, Settings focused).
        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            willPresent notification: UNNotification,
            withCompletionHandler completionHandler:
                @escaping (UNNotificationPresentationOptions) -> Void
        ) {
            completionHandler([.banner, .list])
        }

        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse,
            withCompletionHandler completionHandler: @escaping () -> Void
        ) {
            let request = response.notification.request
            if response.actionIdentifier == switchToDefaultAction {
                center.removeDeliveredNotifications(
                    withIdentifiers: [request.identifier]
                )
                let handler = onSwitchToSystemDefault
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { handler?() }
                }
            }
            completionHandler()
        }
    }
}
