import AppKit
import Foundation
import UserNotifications

/// Bridges Android notifications, incoming/missed calls, SMS messages, and low-battery warnings
/// into native macOS `UserNotifications` (`UNUserNotificationCenter`) with inline replies and actions.
///
/// `[FIX-6]`: Consolidates notification actions onto Protocol V2 envelopes (via `NotificationSyncModule`
/// and `SmsAndCallModule`) and avoids clobbering `NotificationSyncModule`'s `UNUserNotificationCenterDelegate`.
final class NotificationSyncManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {

    enum CategoryID {
        static let androidReplyable = "DROIDLINK_ANDROID_REPLYABLE"
        static let androidStandard  = "DROIDLINK_ANDROID_STANDARD"
        static let incomingCall     = "DROIDLINK_INCOMING_CALL"
        static let smsMessage       = "DROIDLINK_SMS_MESSAGE"
    }

    enum ActionID {
        static let inlineReply = "DROIDLINK_ACTION_REPLY"
        static let dismissRemote = "DROIDLINK_ACTION_DISMISS"
        static let answerCall  = "DROIDLINK_ACTION_CALL_ANSWER"
        static let rejectCall  = "DROIDLINK_ACTION_CALL_REJECT"
        static let replySms    = "DROIDLINK_ACTION_SMS_REPLY"
    }

    var onReplyNotification: ((String, String) -> Void)?
    var onDismissNotification: ((String) -> Void)?
    var onCallAction: ((String, CallActionPayload.Action) -> Void)?
    var onSmsReply: ((SmsReplyPayload) -> Void)?

    private var authorized = false
    private var warnedLowBatteryOnce = false

    /// `UNUserNotificationCenter.current()` requires running inside a `.app` bundle (`bundleIdentifier != nil`).
    /// Checking first ensures CLI `swift test` runs cleanly without crashing.
    private var notificationCenterIfBundled: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }

    /// Configures notification categories. Pass `claimDelegate: false` when `NotificationSyncModule` (V2)
    /// owns `UNUserNotificationCenter.current().delegate` so both modules never fight over delegate ownership.
    func configure(claimDelegate: Bool = true) {
        guard let center = notificationCenterIfBundled else { return }
        if claimDelegate && center.delegate == nil {
            center.delegate = self
        }
        registerCategories(on: center)
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            self?.authorized = granted
        }
    }

    private func registerCategories(on center: UNUserNotificationCenter) {
        let replyAction = UNTextInputNotificationAction(
            identifier: ActionID.inlineReply,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Reply on Android…"
        )
        let dismissAction = UNNotificationAction(
            identifier: ActionID.dismissRemote,
            title: "Dismiss on Phone",
            options: [.destructive]
        )

        let answerAction = UNNotificationAction(
            identifier: ActionID.answerCall,
            title: "Answer on Phone",
            options: [.foreground]
        )
        let rejectAction = UNNotificationAction(
            identifier: ActionID.rejectCall,
            title: "Decline",
            options: [.destructive]
        )

        let smsReplyAction = UNTextInputNotificationAction(
            identifier: ActionID.replySms,
            title: "Reply SMS",
            options: [],
            textInputButtonTitle: "Send SMS",
            textInputPlaceholder: "Write SMS…"
        )

        let catReply = UNNotificationCategory(
            identifier: CategoryID.androidReplyable,
            actions: [replyAction, dismissAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        let catStd = UNNotificationCategory(
            identifier: CategoryID.androidStandard,
            actions: [dismissAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        let catCall = UNNotificationCategory(
            identifier: CategoryID.incomingCall,
            actions: [answerAction, rejectAction],
            intentIdentifiers: [],
            options: []
        )
        let catSms = UNNotificationCategory(
            identifier: CategoryID.smsMessage,
            actions: [smsReplyAction],
            intentIdentifiers: [],
            options: []
        )

        center.getNotificationCategories { existing in
            var merged = Dictionary(uniqueKeysWithValues: existing.map { ($0.identifier, $0) })
            for category in [catReply, catStd, catCall, catSms] {
                merged[category.identifier] = category
            }
            center.setNotificationCategories(Set(merged.values))
        }
    }

    // MARK: Posting Notifications on Mac

    func postAndroidNotification(_ item: V1NotificationPostPayload) {
        guard let center = notificationCenterIfBundled else { return }
        let content = UNMutableNotificationContent()
        content.title = item.title.isEmpty ? item.appName : "\(item.appName) — \(item.title)"
        content.body = item.body
        content.sound = .default
        content.categoryIdentifier = item.canReply ? CategoryID.androidReplyable : CategoryID.androidStandard
        content.userInfo = ["notifKey": item.notifKey, "packageName": item.packageName]

        let reqId = "notif:\(item.notifKey)"
        center.add(UNNotificationRequest(identifier: reqId, content: content, trigger: nil))
    }

    func removeAndroidNotification(notifKey: String) {
        guard let center = notificationCenterIfBundled else { return }
        let reqId = "notif:\(notifKey)"
        center.removeDeliveredNotifications(withIdentifiers: [reqId])
        center.removePendingNotificationRequests(withIdentifiers: [reqId])
    }

    func postCallAlert(_ call: CallEventPayload) {
        guard let center = notificationCenterIfBundled else { return }
        let caller = call.callerName?.isEmpty == false ? "\(call.callerName!) (\(call.phoneNumber))" : call.phoneNumber
        let reqId = "call:\(call.callId)"

        switch call.state {
        case .ringing:
            let content = UNMutableNotificationContent()
            content.title = "📞 Incoming Call on Android"
            content.body = caller.isEmpty ? "Unknown Caller" : caller
            content.sound = .default
            if call.canAnswer || call.canReject {
                content.categoryIdentifier = CategoryID.incomingCall
            }
            content.userInfo = ["callId": call.callId]
            center.add(UNNotificationRequest(identifier: reqId, content: content, trigger: nil))

        case .missed:
            center.removeDeliveredNotifications(withIdentifiers: [reqId])
            let content = UNMutableNotificationContent()
            content.title = "Missed Call on Android"
            content.body = caller.isEmpty ? "Unknown Caller" : caller
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "missed:\(call.callId)", content: content, trigger: nil))

        case .ongoing, .ended:
            center.removeDeliveredNotifications(withIdentifiers: [reqId])
        }
    }

    func postSmsAlert(_ sms: SmsEventPayload) {
        guard let center = notificationCenterIfBundled else { return }
        let sender = sms.senderName?.isEmpty == false ? "\(sms.senderName!) (\(sms.senderNumber))" : sms.senderNumber
        let content = UNMutableNotificationContent()
        content.title = "💬 SMS from \(sender)"
        content.body = sms.body
        content.sound = .default
        content.categoryIdentifier = CategoryID.smsMessage
        content.userInfo = [
            "messageId": sms.messageId,
            "senderNumber": sms.senderNumber,
            "notifKey": sms.notifKey ?? "",
        ]
        center.add(UNNotificationRequest(identifier: "sms:\(sms.messageId)", content: content, trigger: nil))
    }

    func checkLowBatteryWarning(_ battery: PhoneBattery, deviceName: String) {
        if battery.charging || battery.percent > 18 {
            warnedLowBatteryOnce = false
            return
        }
        guard battery.isLow, !warnedLowBatteryOnce, let center = notificationCenterIfBundled else { return }
        warnedLowBatteryOnce = true
        let content = UNMutableNotificationContent()
        content.title = "🪫 \(deviceName) Battery Low (\(battery.percent)%)"
        content.body = "Connect your Android phone to power soon."
        content.sound = .default
        center.add(UNNotificationRequest(identifier: "droidlink.lowbattery", content: content, trigger: nil))
    }

    /// Dispatches a `UNNotificationResponse` through the configured Protocol V2 callbacks.
    /// Shared with `NotificationSyncModule` so a single `UNUserNotificationCenterDelegate` handles all categories.
    func handleLegacyCategoryResponse(actionIdentifier: String, userInfo: [AnyHashable: Any], userText: String?) {
        switch actionIdentifier {
        case ActionID.inlineReply:
            if let text = userText,
               let key = userInfo["notifKey"] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DispatchQueue.main.async { self.onReplyNotification?(key, text) }
            }

        case ActionID.dismissRemote, UNNotificationDismissActionIdentifier:
            if let key = userInfo["notifKey"] as? String, !key.isEmpty {
                DispatchQueue.main.async { self.onDismissNotification?(key) }
            }

        case ActionID.answerCall:
            if let callId = userInfo["callId"] as? String {
                DispatchQueue.main.async { self.onCallAction?(callId, .answer) }
            }

        case ActionID.rejectCall:
            if let callId = userInfo["callId"] as? String {
                DispatchQueue.main.async { self.onCallAction?(callId, .reject) }
            }

        case ActionID.replySms:
            if let text = userText,
               let msgId = userInfo["messageId"] as? String,
               let num = userInfo["senderNumber"] as? String {
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    let notifKey = (userInfo["notifKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let reply = SmsReplyPayload(messageId: msgId, recipientNumber: num, body: clean, notifKey: notifKey)
                    DispatchQueue.main.async { self.onSmsReply?(reply) }
                }
            }

        default:
            break
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userText = (response as? UNTextInputNotificationResponse)?.userText
        handleLegacyCategoryResponse(
            actionIdentifier: response.actionIdentifier,
            userInfo: response.notification.request.content.userInfo,
            userText: userText
        )
        completionHandler()
    }
}
