import Foundation
import AppKit
import SwiftUI
import UserNotifications

public struct MirroredNotificationRecord: Identifiable, Equatable, Sendable {
    public var id: String { "\(deviceId)::\(payload.key)" }
    public let deviceId: String
    public let payload: NotificationPostPayload
    public let receivedAt: Date
}

/// Mirrors Android notifications to macOS Notification Center with app name, app icon attachment,
/// inline reply (`UNTextInputNotificationAction` -> Android `RemoteInput`), and two-way dismissal.
@MainActor
public final class NotificationSyncModule: NSObject, ObservableObject, DroidLinkFeatureModule, UNUserNotificationCenterDelegate {
    @Published public private(set) var activeNotifications: [MirroredNotificationRecord] = []

    public let handledTypes: Set<MessageType> = [
        .notificationPost,
        .notificationUpdate,
        .notificationDismiss
    ]

    private weak var router: DroidLinkTransportRouter?
    private let iconCacheDir: URL
    private let hasValidBundle: Bool

    private static let categoryReplyable = "DROIDLINK_NOTIF_REPLYABLE"
    private static let categoryStandard = "DROIDLINK_NOTIF_STANDARD"
    private static let actionReply = "DROIDLINK_ACTION_REPLY"
    private static let actionDismiss = "DROIDLINK_ACTION_DISMISS"

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
        self.iconCacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkNotificationIcons", isDirectory: true)
        self.hasValidBundle = Bundle.main.bundleIdentifier != nil
        super.init()

        try? FileManager.default.createDirectory(at: iconCacheDir, withIntermediateDirectories: true)
        configureUserNotificationCenter()
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func requestSync(fromDeviceId deviceId: String? = nil) {
        Task {
            try? await router?.send(
                type: .notificationSyncRequest,
                payload: NotificationSyncRequestPayload(includeIcons: true),
                toDeviceId: deviceId
            )
        }
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .notificationPost, .notificationUpdate:
            guard let post = try? envelope.decodePayload(NotificationPostPayload.self) else { return }
            let isUpdate = (envelope.type == .notificationUpdate)
            upsertMirroredNotification(deviceId: envelope.deviceId, payload: post, silentUpdate: isUpdate)

        case .notificationDismiss:
            guard let dismiss = try? envelope.decodePayload(NotificationDismissPayload.self) else { return }
            removeLocalNotification(deviceId: envelope.deviceId, key: dismiss.key)

        default:
            break
        }
    }

    // MARK: - Outgoing Mac -> Android Actions

    public func sendInlineReply(
        deviceId: String,
        notificationKey: String,
        actionId: String? = nil,
        replyText: String
    ) {
        let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        Task {
            try? await router?.send(
                type: .notificationReply,
                payload: NotificationReplyPayload(
                    key: notificationKey,
                    actionId: actionId,
                    replyText: trimmed
                ),
                toDeviceId: deviceId
            )
        }
    }

    public func dismissNotification(deviceId: String, notificationKey: String, packageName: String? = nil) {
        removeLocalNotification(deviceId: deviceId, key: notificationKey)
        Task {
            try? await router?.send(
                type: .notificationDismiss,
                payload: NotificationDismissPayload(key: notificationKey, packageName: packageName),
                toDeviceId: deviceId
            )
        }
    }

    public func triggerNotificationAction(deviceId: String, notificationKey: String, actionId: String) {
        Task {
            try? await router?.send(
                type: .notificationAction,
                payload: NotificationActionPayload(key: notificationKey, actionId: actionId),
                toDeviceId: deviceId
            )
        }
    }

    // MARK: - Local Notification Center Presentation

    private func configureUserNotificationCenter() {
        guard hasValidBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let replyAction = UNTextInputNotificationAction(
            identifier: Self.actionReply,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Type reply…"
        )
        let dismissAction = UNNotificationAction(
            identifier: Self.actionDismiss,
            title: "Dismiss on Phone",
            options: [.destructive]
        )

        let replyableCategory = UNNotificationCategory(
            identifier: Self.categoryReplyable,
            actions: [replyAction, dismissAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        let standardCategory = UNNotificationCategory(
            identifier: Self.categoryStandard,
            actions: [dismissAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        center.setNotificationCategories([replyableCategory, standardCategory])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func upsertMirroredNotification(
        deviceId: String,
        payload: NotificationPostPayload,
        silentUpdate: Bool
    ) {
        let record = MirroredNotificationRecord(
            deviceId: deviceId,
            payload: payload,
            receivedAt: Date()
        )
        if let idx = activeNotifications.firstIndex(where: { $0.id == record.id }) {
            activeNotifications[idx] = record
        } else {
            activeNotifications.insert(record, at: 0)
        }

        guard hasValidBundle else { return }

        let content = UNMutableNotificationContent()
        content.title = payload.title.isEmpty ? payload.appName : "\(payload.appName) • \(payload.title)"
        content.subtitle = payload.subText ?? ""
        content.body = payload.bigText ?? payload.text
        content.sound = silentUpdate ? nil : .default
        content.threadIdentifier = "\(deviceId)::\(payload.packageName)"
        content.categoryIdentifier = payload.canReply ? Self.categoryReplyable : Self.categoryStandard
        content.userInfo = [
            "deviceId": deviceId,
            "notificationKey": payload.key,
            "packageName": payload.packageName,
            "replyActionId": payload.actions.first(where: { $0.isReply })?.id ?? ""
        ]

        if let iconB64 = payload.appIconBase64,
           let attachment = createIconAttachment(base64Png: iconB64, identifier: payload.packageName) {
            content.attachments = [attachment]
        }

        let request = UNNotificationRequest(
            identifier: record.id,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    private func removeLocalNotification(deviceId: String, key: String) {
        let compositeId = "\(deviceId)::\(key)"
        activeNotifications.removeAll { $0.id == compositeId }
        guard hasValidBundle else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [compositeId])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [compositeId])
    }

    private func createIconAttachment(base64Png: String, identifier: String) -> UNNotificationAttachment? {
        guard let data = Data(base64Encoded: base64Png) else { return nil }
        let fileName = "\(identifier.replacingOccurrences(of: ".", with: "_"))_\(UUID().uuidString.prefix(8)).png"
        let fileURL = iconCacheDir.appendingPathComponent(fileName)
        do {
            try data.write(to: fileURL, options: [.atomic])
            return try UNNotificationAttachment(identifier: "appIcon", url: fileURL, options: nil)
        } catch {
            return nil
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        guard let deviceId = info["deviceId"] as? String,
              let key = info["notificationKey"] as? String else {
            return
        }
        let packageName = info["packageName"] as? String
        let replyActionId = (info["replyActionId"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        await MainActor.run {
            switch response.actionIdentifier {
            case Self.actionReply:
                if let textResp = response as? UNTextInputNotificationResponse {
                    self.sendInlineReply(
                        deviceId: deviceId,
                        notificationKey: key,
                        actionId: replyActionId,
                        replyText: textResp.userText
                    )
                }
            case Self.actionDismiss, UNNotificationDismissActionIdentifier:
                self.dismissNotification(
                    deviceId: deviceId,
                    notificationKey: key,
                    packageName: packageName
                )
            default:
                break
            }
        }
    }
}

// MARK: - SwiftUI Notification Feed View

public struct NotificationFeedView: View {
    @ObservedObject private var module: NotificationSyncModule
    @State private var replyDrafts: [String: String] = [:]

    public init(module: NotificationSyncModule) {
        self.module = module
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Notifications")
                    .font(.headline)
                Spacer()
                Button("Sync") {
                    module.requestSync()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if module.activeNotifications.isEmpty {
                Text("No active Android notifications.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(module.activeNotifications) { item in
                            notificationCard(item)
                        }
                    }
                }
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private func notificationCard(_ item: MirroredNotificationRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                if let b64 = item.payload.appIconBase64,
                   let data = Data(base64Encoded: b64),
                   let nsImg = NSImage(data: data) {
                    Image(nsImage: nsImg)
                        .resizable()
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: "bell.badge.fill")
                        .frame(width: 28, height: 28)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.payload.appName)
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                    Text(item.payload.title)
                        .font(.subheadline.bold())
                    Text(item.payload.bigText ?? item.payload.text)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                }

                Spacer()

                Button {
                    module.dismissNotification(
                        deviceId: item.deviceId,
                        notificationKey: item.payload.key,
                        packageName: item.payload.packageName
                    )
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if item.payload.canReply {
                HStack(spacing: 8) {
                    TextField(
                        "Reply in \(item.payload.appName)…",
                        text: Binding(
                            get: { replyDrafts[item.id] ?? "" },
                            set: { replyDrafts[item.id] = $0 }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        submitReply(for: item)
                    }

                    Button("Send") {
                        submitReply(for: item)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func submitReply(for item: MirroredNotificationRecord) {
        let text = replyDrafts[item.id] ?? ""
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let replyActionId = item.payload.actions.first(where: { $0.isReply })?.id
        module.sendInlineReply(
            deviceId: item.deviceId,
            notificationKey: item.payload.key,
            actionId: replyActionId,
            replyText: text
        )
        replyDrafts[item.id] = ""
    }
}
