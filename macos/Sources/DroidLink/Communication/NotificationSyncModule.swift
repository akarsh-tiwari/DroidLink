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
/// rich Notification.Action buttons (inline reply, Mark as Read, Archive, Delete, custom actions),
/// two-way dismissal, and bidirectional per-app notification filtering.
///
/// `[FIX-6]`: Acts as the unified `UNUserNotificationCenterDelegate` for Protocol V2 notifications,
/// incoming calls, and SMS inline replies so there is zero delegate contention.
@MainActor
public final class NotificationSyncModule: NSObject, ObservableObject, DroidLinkFeatureModule, UNUserNotificationCenterDelegate {
    @Published public private(set) var activeNotifications: [MirroredNotificationRecord] = []
    @Published public private(set) var installedAppsByDevice: [String: [InstalledAppInfo]] = [:]
    @Published public private(set) var filterRulesByPackage: [String: NotificationFilterRule] = [:]

    /// `[FIX-6]` Unified fallback handler for non-V2-keyed notification center responses (calls, SMS, legacy banners).
    public var onUnhandledNotificationResponse: ((String, [AnyHashable: Any], String?) -> Void)?

    public let handledTypes: Set<MessageType> = [
        .notificationPost,
        .notificationUpdate,
        .notificationDismiss,
        .installedAppsResponse,
        .notificationFilterSync
    ]

    private weak var router: DroidLinkTransportRouter?
    private let iconCacheDir: URL
    private let filterStoreURL: URL
    private let hasValidBundle: Bool
    private var registeredCategories: [String: UNNotificationCategory] = [:]

    nonisolated private static let categoryReplyable = "DROIDLINK_NOTIF_REPLYABLE"
    nonisolated private static let categoryStandard = "DROIDLINK_NOTIF_STANDARD"
    nonisolated private static let actionReply = "DROIDLINK_ACTION_REPLY"
    nonisolated private static let actionDismiss = "DROIDLINK_ACTION_DISMISS"
    nonisolated private static let dynamicActionPrefix = "DROIDLINK_RICH_ACTION::"

    public init(router: DroidLinkTransportRouter? = nil, directory: URL? = nil) {
        self.router = router
        let baseDir = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("DroidLink", isDirectory: true)
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.iconCacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidLinkNotificationIcons", isDirectory: true)
        self.filterStoreURL = baseDir.appendingPathComponent("notification-filters-v2.json")
        self.hasValidBundle = Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
        super.init()

        try? FileManager.default.createDirectory(at: iconCacheDir, withIntermediateDirectories: true)
        loadFilterRules()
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

    public func requestInstalledApps(fromDeviceId deviceId: String? = nil, includeIcons: Bool = true) {
        Task {
            try? await router?.send(
                type: .installedAppsRequest,
                payload: InstalledAppsRequestPayload(includeIcons: includeIcons),
                toDeviceId: deviceId
            )
        }
    }

    public func isPackageAllowed(_ packageName: String) -> Bool {
        filterRulesByPackage[packageName]?.allowed ?? true
    }

    public func setAppAllowed(
        deviceId: String? = nil,
        packageName: String,
        allowed: Bool,
        updatedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        let rule = NotificationFilterRule(packageName: packageName, allowed: allowed, updatedAtMs: updatedAtMs)
        filterRulesByPackage[packageName] = rule
        applyFilterRuleToInstalledApps(rule)
        if !allowed {
            activeNotifications.removeAll { $0.payload.packageName == packageName }
        }
        persistFilterRules()

        Task {
            try? await router?.send(
                type: .notificationFilterSync,
                payload: NotificationFilterSyncPayload(rules: [rule], replaceAll: false),
                toDeviceId: deviceId
            )
        }
    }

    public func pushAllFilterRules(toDeviceId deviceId: String? = nil) {
        let allRules = Array(filterRulesByPackage.values)
        guard !allRules.isEmpty else { return }
        Task {
            try? await router?.send(
                type: .notificationFilterSync,
                payload: NotificationFilterSyncPayload(rules: allRules, replaceAll: false),
                toDeviceId: deviceId
            )
        }
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .notificationPost, .notificationUpdate:
            guard let post = try? envelope.decodePayload(NotificationPostPayload.self) else { return }
            guard isPackageAllowed(post.packageName) else { return }
            let isUpdate = (envelope.type == .notificationUpdate)
            upsertMirroredNotification(deviceId: envelope.deviceId, payload: post, silentUpdate: isUpdate)

        case .notificationDismiss:
            guard let dismiss = try? envelope.decodePayload(NotificationDismissPayload.self) else { return }
            removeLocalNotification(deviceId: envelope.deviceId, key: dismiss.key)

        case .installedAppsResponse:
            guard let resp = try? envelope.decodePayload(InstalledAppsResponsePayload.self) else { return }
            var mergedApps: [InstalledAppInfo] = []
            for var app in resp.apps {
                if let localRule = filterRulesByPackage[app.packageName] {
                    if localRule.updatedAtMs >= app.updatedAtMs {
                        app.allowed = localRule.allowed
                    } else {
                        filterRulesByPackage[app.packageName] = NotificationFilterRule(
                            packageName: app.packageName,
                            allowed: app.allowed,
                            updatedAtMs: app.updatedAtMs
                        )
                    }
                } else {
                    filterRulesByPackage[app.packageName] = NotificationFilterRule(
                        packageName: app.packageName,
                        allowed: app.allowed,
                        updatedAtMs: app.updatedAtMs
                    )
                }
                mergedApps.append(app)
            }
            installedAppsByDevice[envelope.deviceId] = mergedApps.sorted {
                $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
            }
            persistFilterRules()

        case .notificationFilterSync:
            guard let sync = try? envelope.decodePayload(NotificationFilterSyncPayload.self) else { return }
            if sync.replaceAll {
                filterRulesByPackage.removeAll()
            }
            for rule in sync.rules {
                let existing = filterRulesByPackage[rule.packageName]
                if existing == nil || rule.updatedAtMs >= (existing?.updatedAtMs ?? 0) {
                    filterRulesByPackage[rule.packageName] = rule
                    applyFilterRuleToInstalledApps(rule)
                    if !rule.allowed {
                        activeNotifications.removeAll { $0.payload.packageName == rule.packageName }
                    }
                }
            }
            persistFilterRules()

        default:
            break
        }
    }

    // MARK: - Outgoing Mac -> Android Actions (Protocol V2)

    public func sendInlineReply(
        deviceId: String?,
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

    public func dismissNotification(deviceId: String?, notificationKey: String, packageName: String? = nil) {
        if let deviceId {
            removeLocalNotification(deviceId: deviceId, key: notificationKey)
        } else {
            activeNotifications.removeAll { $0.payload.key == notificationKey }
        }
        Task {
            try? await router?.send(
                type: .notificationDismiss,
                payload: NotificationDismissPayload(key: notificationKey, packageName: packageName),
                toDeviceId: deviceId
            )
        }
    }

    public func triggerNotificationAction(deviceId: String?, notificationKey: String, actionId: String) {
        Task {
            try? await router?.send(
                type: .notificationAction,
                payload: NotificationActionPayload(key: notificationKey, actionId: actionId),
                toDeviceId: deviceId
            )
        }
    }

    /// Builds a deterministic macOS UNNotificationCategory descriptor for a notification's actions.
    public static func buildCategoryIdentifier(for actions: [NotificationActionItem], canReply: Bool) -> String {
        guard !actions.isEmpty else {
            return canReply ? categoryReplyable : categoryStandard
        }
        let signature = actions.prefix(4).map { "\($0.id):\($0.isReply ? "r" : ($0.semanticAction ?? "c"))" }.joined(separator: "|")
        return "DROIDLINK_DYN_\(abs(signature.hashValue))"
    }

    public static func buildUNActions(for actions: [NotificationActionItem], canReply: Bool) -> [UNNotificationAction] {
        var result: [UNNotificationAction] = []
        var hasReplyAction = false
        for item in actions.prefix(4) {
            if item.isReply {
                hasReplyAction = true
                result.append(
                    UNTextInputNotificationAction(
                        identifier: "\(dynamicActionPrefix)\(item.id)",
                        title: item.title.isEmpty ? "Reply" : item.title,
                        options: [],
                        textInputButtonTitle: "Send",
                        textInputPlaceholder: "Type reply…"
                    )
                )
            } else {
                let options: UNNotificationActionOptions = (item.semanticAction == "delete") ? [.destructive] : []
                result.append(
                    UNNotificationAction(
                        identifier: "\(dynamicActionPrefix)\(item.id)",
                        title: item.title,
                        options: options
                    )
                )
            }
        }
        if canReply && !hasReplyAction {
            result.insert(
                UNTextInputNotificationAction(
                    identifier: Self.actionReply,
                    title: "Reply",
                    options: [],
                    textInputButtonTitle: "Send",
                    textInputPlaceholder: "Type reply…"
                ),
                at: 0
            )
        }
        result.append(
            UNNotificationAction(
                identifier: Self.actionDismiss,
                title: "Dismiss on Phone",
                options: [.destructive]
            )
        )
        return result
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

        registeredCategories[Self.categoryReplyable] = replyableCategory
        registeredCategories[Self.categoryStandard] = standardCategory
        center.setNotificationCategories(Set(registeredCategories.values))
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func ensureCategoryRegistered(for payload: NotificationPostPayload) -> String {
        let catId = Self.buildCategoryIdentifier(for: payload.actions, canReply: payload.canReply)
        guard hasValidBundle else { return catId }
        if registeredCategories[catId] == nil {
            let unActions = Self.buildUNActions(for: payload.actions, canReply: payload.canReply)
            let category = UNNotificationCategory(
                identifier: catId,
                actions: unActions,
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
            registeredCategories[catId] = category
            // Cap dynamic categories so UNUserNotificationCenter stays lightweight.
            if registeredCategories.count > 48 {
                let removable = registeredCategories.keys.filter {
                    $0 != Self.categoryReplyable && $0 != Self.categoryStandard && $0 != catId
                }
                if let oldest = removable.first {
                    registeredCategories.removeValue(forKey: oldest)
                }
            }
            UNUserNotificationCenter.current().setNotificationCategories(Set(registeredCategories.values))
        }
        return catId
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

        let categoryId = ensureCategoryRegistered(for: payload)
        let content = UNMutableNotificationContent()
        content.title = payload.title.isEmpty ? payload.appName : "\(payload.appName) • \(payload.title)"
        content.subtitle = payload.subText ?? ""
        content.body = payload.bigText ?? payload.text
        content.sound = silentUpdate ? nil : .default
        content.threadIdentifier = "\(deviceId)::\(payload.packageName)"
        content.categoryIdentifier = categoryId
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

    private func applyFilterRuleToInstalledApps(_ rule: NotificationFilterRule) {
        for (devId, var apps) in installedAppsByDevice {
            if let idx = apps.firstIndex(where: { $0.packageName == rule.packageName }) {
                apps[idx].allowed = rule.allowed
                installedAppsByDevice[devId] = apps
            }
        }
    }

    private func loadFilterRules() {
        guard let data = try? Data(contentsOf: filterStoreURL),
              let rules = try? ProtocolCodec.decoder.decode([NotificationFilterRule].self, from: data) else {
            return
        }
        filterRulesByPackage = Dictionary(uniqueKeysWithValues: rules.map { ($0.packageName, $0) })
    }

    private func persistFilterRules() {
        let list = Array(filterRulesByPackage.values)
        if let data = try? ProtocolCodec.encoder.encode(list) {
            try? data.write(to: filterStoreURL, options: [.atomic])
        }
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
        let actionId = response.actionIdentifier
        let userText = (response as? UNTextInputNotificationResponse)?.userText

        guard let deviceId = info["deviceId"] as? String,
              let key = info["notificationKey"] as? String else {
            // Forward incoming call / SMS / legacy banner actions cleanly to the unified bridge
            let boxedInfo = info.reduce(into: [String: String]()) { acc, entry in
                if let k = entry.key as? String, let v = entry.value as? String {
                    acc[k] = v
                }
            }
            await MainActor.run {
                self.onUnhandledNotificationResponse?(actionId, boxedInfo, userText)
            }
            return
        }
        let packageName = info["packageName"] as? String
        let replyActionId = (info["replyActionId"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        await MainActor.run {
            if actionId.hasPrefix(Self.dynamicActionPrefix) {
                let rawId = String(actionId.dropFirst(Self.dynamicActionPrefix.count))
                if let text = userText {
                    self.sendInlineReply(
                        deviceId: deviceId,
                        notificationKey: key,
                        actionId: rawId,
                        replyText: text
                    )
                } else {
                    self.triggerNotificationAction(
                        deviceId: deviceId,
                        notificationKey: key,
                        actionId: rawId
                    )
                }
                return
            }

            switch actionId {
            case Self.actionReply:
                if let text = userText {
                    self.sendInlineReply(
                        deviceId: deviceId,
                        notificationKey: key,
                        actionId: replyActionId,
                        replyText: text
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

                Menu {
                    Button("Mute \(item.payload.appName)") {
                        module.setAppAllowed(
                            deviceId: item.deviceId,
                            packageName: item.payload.packageName,
                            allowed: false
                        )
                    }
                    Button("Dismiss on Phone", role: .destructive) {
                        module.dismissNotification(
                            deviceId: item.deviceId,
                            notificationKey: item.payload.key,
                            packageName: item.payload.packageName
                        )
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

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

            let nonReplyActions = item.payload.actions.filter { !$0.isReply }
            if !nonReplyActions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(nonReplyActions.prefix(4)) { action in
                        Button {
                            module.triggerNotificationAction(
                                deviceId: item.deviceId,
                                notificationKey: item.payload.key,
                                actionId: action.id
                            )
                        } label: {
                            Label(action.title, systemImage: symbol(for: action.semanticAction))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(action.semanticAction == "delete" ? .red : .accentColor)
                    }
                }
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

    private func symbol(for semantic: String?) -> String {
        switch semantic {
        case "mark_read": return "checkmark.circle"
        case "archive": return "archivebox"
        case "delete": return "trash"
        default: return "bolt.fill"
        }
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
