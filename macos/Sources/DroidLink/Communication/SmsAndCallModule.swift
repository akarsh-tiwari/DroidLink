#if canImport(AppKit)
import AppKit
#endif
import Foundation
import SwiftUI
import UserNotifications

public struct PendingSmsStatus: Equatable, Sendable {
    public let requestId: String
    public let success: Bool?
    public let errorMessage: String?
}

/// `[FIX-6]` Canonical Protocol V2 call state control actions.
public enum CallControlCommand: Equatable, Sendable {
    case answer
    case decline(rejectSms: String? = nil)
    case end
    case mute(Bool)
}

/// Manages multi-device SMS/MMS conversations with dual-SIM slot selection (`[FIX-6]`),
/// sending SMS replies from Mac over Protocol V2 (`sms_send`), paginated Android Call History sync,
/// dialing/answering/declining/ending/muting calls via Protocol V2 (`call_answer`/`call_decline`/`call_end`/`call_mute`),
/// and displaying missed call alerts.
@MainActor
public final class SmsAndCallModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var threadsByDevice: [String: [SmsThreadItem]] = [:]
    @Published public private(set) var messagesByThreadKey: [String: [SmsMessageItem]] = [:]
    @Published public private(set) var activeCallByDevice: [String: CallStatePayload] = [:]
    @Published public private(set) var missedCalls: [(deviceId: String, alert: CallMissedAlertPayload)] = []
    @Published public private(set) var lastSendResult: PendingSmsStatus?
    @Published public private(set) var callHistoryByDevice: [String: [CallHistoryEntry]] = [:]
    @Published public private(set) var hasMoreCallHistoryByDevice: [String: Bool] = [:]
    @Published public private(set) var callLogPermissionGrantedByDevice: [String: Bool] = [:]
    @Published public private(set) var lastDialResult: CallDialResultPayload?
    @Published public var confirmBeforeDial: Bool = false
    /// Dual-SIM slot preference (`nil` = default SIM, `0` = SIM 1, `1` = SIM 2).
    @Published public var selectedSimSlot: Int? = nil
    /// Cached MMS image thumbnail payloads keyed by `messageId` for inline thread previews (`[FEAT-3]`).
    @Published public private(set) var mmsThumbnailDataByMessageId: [String: Data] = [:]

    /// Hook invoked whenever live call state changes (`ringing` / `offhook` / `idle` / `disconnected`).
    public var onCallStateChanged: ((_ deviceId: String, _ call: CallStatePayload) -> Void)?

    public let handledTypes: Set<MessageType> = [
        .smsThreadsResponse,
        .smsMessagesResponse,
        .smsSendResult,
        .smsReceived,
        .callState,
        .callMissedAlert,
        .callHistoryResponse,
        .callDialResult
    ]

    private weak var router: DroidLinkTransportRouter?
    private let hasValidBundle: Bool

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
        self.hasValidBundle = Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    // MARK: - SMS Actions (Protocol V2 with Dual-SIM `simSlot`)

    public func refreshThreads(deviceId: String? = nil, limit: Int = 40, offset: Int = 0) {
        Task {
            try? await router?.send(
                type: .smsThreadsRequest,
                payload: SmsThreadsRequestPayload(limit: limit, offset: offset),
                toDeviceId: deviceId
            )
        }
    }

    public func loadMessages(deviceId: String, threadId: String, limit: Int = 80, beforeTimestamp: Int64? = nil) {
        Task {
            try? await router?.send(
                type: .smsMessagesRequest,
                payload: SmsMessagesRequestPayload(threadId: threadId, limit: limit, beforeTimestamp: beforeTimestamp),
                toDeviceId: deviceId
            )
        }
    }

    public func sendSms(
        deviceId: String?,
        address: String,
        body: String,
        threadId: String? = nil,
        simSlot: Int? = nil
    ) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let requestId = UUID().uuidString
        let effectiveSimSlot = simSlot ?? selectedSimSlot
        lastSendResult = PendingSmsStatus(requestId: requestId, success: nil, errorMessage: nil)

        Task {
            try? await router?.send(
                type: .smsSend,
                payload: SmsSendPayload(
                    requestId: requestId,
                    address: address,
                    body: trimmed,
                    threadId: threadId,
                    simSlot: effectiveSimSlot
                ),
                toDeviceId: deviceId
            )
        }
    }

    // MARK: - Call History & Dialer Actions (Protocol V2 with Dual-SIM `simSlot`)

    public func requestCallHistory(deviceId: String? = nil, limit: Int = 40, offset: Int = 0) {
        Task {
            try? await router?.send(
                type: .callHistoryRequest,
                payload: CallHistoryRequestPayload(limit: limit, offset: offset),
                toDeviceId: deviceId
            )
        }
    }

    public func loadMoreCallHistory(deviceId: String, pageSize: Int = 40) {
        let currentCount = callHistoryByDevice[deviceId]?.count ?? 0
        requestCallHistory(deviceId: deviceId, limit: pageSize, offset: currentCount)
    }

    public func dial(deviceId: String? = nil, phoneNumber: String, simSlot: Int? = nil, confirmed: Bool? = nil) {
        let cleaned = phoneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let isConfirmed = confirmed ?? !confirmBeforeDial
        let effectiveSimSlot = simSlot ?? selectedSimSlot
        Task {
            try? await router?.send(
                type: .callDial,
                payload: CallDialPayload(phoneNumber: cleaned, simSlot: effectiveSimSlot, confirmed: isConfirmed),
                toDeviceId: deviceId
            )
        }
    }

    public func performCallControl(deviceId: String?, callId: String?, command: CallControlCommand) {
        switch command {
        case .answer:
            answerCall(deviceId: deviceId, callId: callId)
        case .decline(let rejectSms):
            declineCall(deviceId: deviceId, callId: callId, rejectSms: rejectSms)
        case .end:
            endCall(deviceId: deviceId, callId: callId)
        case .mute(let muted):
            setCallMuted(deviceId: deviceId, muted: muted)
        }
    }

    public func answerCall(deviceId: String?, callId: String? = nil) {
        Task {
            try? await router?.send(
                type: .callAnswer,
                payload: CallAnswerPayload(callId: callId),
                toDeviceId: deviceId
            )
        }
    }

    public func declineCall(deviceId: String?, callId: String? = nil, rejectSms: String? = nil) {
        Task {
            try? await router?.send(
                type: .callDecline,
                payload: CallDeclinePayload(callId: callId, rejectSms: rejectSms),
                toDeviceId: deviceId
            )
        }
    }

    public func endCall(deviceId: String?, callId: String? = nil) {
        Task {
            try? await router?.send(
                type: .callEnd,
                payload: CallEndPayload(callId: callId),
                toDeviceId: deviceId
            )
        }
    }

    public func setCallMuted(deviceId: String?, muted: Bool) {
        Task {
            try? await router?.send(
                type: .callMute,
                payload: CallMutePayload(muted: muted),
                toDeviceId: deviceId
            )
        }
    }

    public func clearMissedCalls() {
        missedCalls.removeAll()
    }

    public func registerMmsThumbnail(_ imageData: Data, forMessageId messageId: String) {
        guard !imageData.isEmpty else { return }
        mmsThumbnailDataByMessageId[messageId] = imageData
    }

    // MARK: - DroidLinkFeatureModule

    public func handle(envelope: RawWireEnvelope) async {
        let devId = envelope.deviceId

        switch envelope.type {
        case .smsThreadsResponse:
            guard let resp = try? envelope.decodePayload(SmsThreadsResponsePayload.self) else { return }
            threadsByDevice[devId] = resp.threads.sorted { $0.timestamp > $1.timestamp }

        case .smsMessagesResponse:
            guard let resp = try? envelope.decodePayload(SmsMessagesResponsePayload.self) else { return }
            let key = Self.threadKey(deviceId: devId, threadId: resp.threadId)
            messagesByThreadKey[key] = resp.messages.sorted { $0.timestamp < $1.timestamp }

        case .smsSendResult:
            guard let res = try? envelope.decodePayload(SmsSendResultPayload.self) else { return }
            lastSendResult = PendingSmsStatus(
                requestId: res.requestId,
                success: res.success,
                errorMessage: res.errorMessage
            )
            if res.success, let threadId = res.threadId {
                loadMessages(deviceId: devId, threadId: threadId)
                refreshThreads(deviceId: devId)
            }

        case .smsReceived:
            guard let msg = try? envelope.decodePayload(SmsMessageItem.self) else { return }
            let key = Self.threadKey(deviceId: devId, threadId: msg.threadId)
            var current = messagesByThreadKey[key] ?? []
            if !current.contains(where: { $0.messageId == msg.messageId }) {
                current.append(msg)
                current.sort { $0.timestamp < $1.timestamp }
                messagesByThreadKey[key] = current
            }
            refreshThreads(deviceId: devId)
            postMacAlert(
                id: "sms_\(msg.messageId)",
                title: msg.contactName ?? msg.address,
                body: msg.body,
                categoryIdentifier: NotificationSyncManager.CategoryID.smsMessage,
                userInfo: [
                    "messageId": msg.messageId,
                    "senderNumber": msg.address,
                    "threadId": msg.threadId
                ]
            )

        case .callState:
            guard let call = try? envelope.decodePayload(CallStatePayload.self) else { return }
            if call.state == "idle" || call.state == "disconnected" {
                activeCallByDevice.removeValue(forKey: devId)
            } else {
                activeCallByDevice[devId] = call
                if call.state == "ringing" {
                    postMacAlert(
                        id: "call_\(call.callId)",
                        title: "Incoming Call",
                        body: call.contactName.map { "\($0) (\(call.phoneNumber))" } ?? call.phoneNumber,
                        categoryIdentifier: NotificationSyncManager.CategoryID.incomingCall,
                        userInfo: ["callId": call.callId]
                    )
                }
            }
            onCallStateChanged?(devId, call)

        case .callMissedAlert:
            guard let missed = try? envelope.decodePayload(CallMissedAlertPayload.self) else { return }
            missedCalls.insert((deviceId: devId, alert: missed), at: 0)
            postMacAlert(
                id: "missed_\(missed.callId)",
                title: "Missed Call",
                body: missed.contactName.map { "\($0) (\(missed.phoneNumber))" } ?? missed.phoneNumber
            )

        case .callHistoryResponse:
            guard let resp = try? envelope.decodePayload(CallHistoryResponsePayload.self) else { return }
            callLogPermissionGrantedByDevice[devId] = resp.permissionGranted
            hasMoreCallHistoryByDevice[devId] = resp.hasMore
            if resp.offset == 0 {
                callHistoryByDevice[devId] = resp.entries.sorted { $0.timestamp > $1.timestamp }
            } else {
                var existing = callHistoryByDevice[devId] ?? []
                let seenIds = Set(existing.map(\.callId))
                for entry in resp.entries where !seenIds.contains(entry.callId) {
                    existing.append(entry)
                }
                callHistoryByDevice[devId] = existing.sorted { $0.timestamp > $1.timestamp }
            }

        case .callDialResult:
            guard let res = try? envelope.decodePayload(CallDialResultPayload.self) else { return }
            lastDialResult = res

        default:
            break
        }
    }

    public static func threadKey(deviceId: String, threadId: String) -> String {
        "\(deviceId)::\(threadId)"
    }

    private func postMacAlert(
        id: String,
        title: String,
        body: String,
        categoryIdentifier: String? = nil,
        userInfo: [AnyHashable: Any] = [:]
    ) {
        guard hasValidBundle else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let categoryIdentifier {
            content.categoryIdentifier = categoryIdentifier
        }
        if !userInfo.isEmpty {
            content.userInfo = userInfo
        }
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

// MARK: - SwiftUI Views (SMS Inbox + Dual-SIM Selector + Dialer + Active Call Banner)

public struct IncomingCallBannerView: View {
    @ObservedObject private var module: SmsAndCallModule
    private let deviceId: String

    public init(module: SmsAndCallModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    public var body: some View {
        if let call = module.activeCallByDevice[deviceId] {
            HStack(spacing: 12) {
                Image(systemName: call.state == "ringing" ? "phone.arrow.down.left.fill" : "phone.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(Circle().fill(call.state == "ringing" ? Color.green : Color.blue))

                VStack(alignment: .leading, spacing: 2) {
                    Text(call.contactName ?? call.phoneNumber)
                        .font(.headline)
                    Text("\(call.phoneNumber) • \(call.state.capitalized)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if call.state == "ringing" {
                    Button("Decline") {
                        module.declineCall(deviceId: deviceId, callId: call.callId)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)

                    Button("Answer") {
                        module.answerCall(deviceId: deviceId, callId: call.callId)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                } else {
                    Button(call.isMuted ? "Unmute" : "Mute") {
                        module.setCallMuted(deviceId: deviceId, muted: !call.isMuted)
                    }
                    .buttonStyle(.bordered)

                    Button("End Call") {
                        module.endCall(deviceId: deviceId, callId: call.callId)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.4), lineWidth: 1))
        }
    }
}

public struct SmsAndCallView: View {
    @ObservedObject private var module: SmsAndCallModule
    private let deviceId: String

    @State private var selectedThreadId: String?
    @State private var draftSms: String = ""
    @State private var dialNumber: String = ""

    public init(module: SmsAndCallModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    private var threads: [SmsThreadItem] {
        module.threadsByDevice[deviceId] ?? []
    }

    private var selectedThread: SmsThreadItem? {
        threads.first { $0.threadId == selectedThreadId }
    }

    private var messages: [SmsMessageItem] {
        guard let tid = selectedThreadId else { return [] }
        return module.messagesByThreadKey[SmsAndCallModule.threadKey(deviceId: deviceId, threadId: tid)] ?? []
    }

    public var body: some View {
        VStack(spacing: 10) {
            IncomingCallBannerView(module: module, deviceId: deviceId)

            // Quick Dial Bar + Dual-SIM Selector
            HStack(spacing: 8) {
                TextField("Dial phone number…", text: $dialNumber)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        module.dial(deviceId: deviceId, phoneNumber: dialNumber)
                    }

                Picker("SIM", selection: $module.selectedSimSlot) {
                    Text("Default SIM").tag(Optional<Int>.none)
                    Text("SIM 1").tag(Optional<Int>.some(0))
                    Text("SIM 2").tag(Optional<Int>.some(1))
                }
                .pickerStyle(.menu)
                .frame(width: 112)

                Button("Call") {
                    module.dial(deviceId: deviceId, phoneNumber: dialNumber)
                }
                .buttonStyle(.borderedProminent)
                .disabled(dialNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button("Refresh SMS") {
                    module.refreshThreads(deviceId: deviceId)
                }
                .buttonStyle(.bordered)
            }

            if !module.missedCalls.isEmpty {
                HStack {
                    Image(systemName: "phone.down.fill").foregroundStyle(.red)
                    Text("Missed calls: \(module.missedCalls.count) (Latest: \(module.missedCalls.first?.alert.contactName ?? module.missedCalls.first?.alert.phoneNumber ?? ""))")
                        .font(.caption)
                    Spacer()
                    Button("Call Back") {
                        if let latest = module.missedCalls.first {
                            module.dial(deviceId: latest.deviceId, phoneNumber: latest.alert.phoneNumber)
                        }
                    }
                    .controlSize(.small)
                    Button("Clear") { module.clearMissedCalls() }
                        .controlSize(.small)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.1)))
            }

            HSplitView {
                // Threads Sidebar
                List(threads, selection: $selectedThreadId) { thread in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(thread.contactName ?? thread.addresses.first ?? "Unknown")
                                .font(.subheadline.bold())
                            Spacer()
                            if thread.unreadCount > 0 {
                                Text("\(thread.unreadCount)")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.accentColor))
                                    .foregroundStyle(.white)
                            }
                        }
                        Text(thread.snippet)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .tag(thread.threadId)
                    .padding(.vertical, 2)
                }
                .frame(minWidth: 200, maxWidth: 280)
                .onChange(of: selectedThreadId) { _, newValue in
                    if let tid = newValue {
                        module.loadMessages(deviceId: deviceId, threadId: tid)
                    }
                }

                // Conversation Detail
                VStack(spacing: 8) {
                    if let thread = selectedThread {
                        HStack {
                            Text(thread.contactName ?? thread.addresses.joined(separator: ", "))
                                .font(.headline)
                            Spacer()
                            if let phone = thread.addresses.first {
                                Button {
                                    module.dial(deviceId: deviceId, phoneNumber: phone)
                                } label: {
                                    Label("Call", systemImage: "phone.fill")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 8)

                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(messages) { msg in
                                    HStack {
                                        if !msg.isIncoming { Spacer(minLength: 48) }
                                        VStack(alignment: .leading, spacing: 4) {
                                            #if canImport(AppKit)
                                            if let thumbData = module.mmsThumbnailDataByMessageId[msg.messageId],
                                               let thumbImage = NSImage(data: thumbData) {
                                                Image(nsImage: thumbImage)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(maxWidth: 210, maxHeight: 150)
                                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                            } else if msg.isMms && msg.attachmentMimeTypes.contains(where: { $0.hasPrefix("image/") }) {
                                                Label("MMS Image Attachment", systemImage: "photo.fill")
                                                    .font(.caption.bold())
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 5)
                                                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.18)))
                                            }
                                            #endif
                                            Text(msg.body)
                                                .font(.body)
                                                .padding(10)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 12)
                                                        .fill(msg.isIncoming ? Color(nsColor: .controlBackgroundColor) : Color.accentColor)
                                                )
                                                .foregroundStyle(msg.isIncoming ? Color.primary : Color.white)
                                        }
                                        if msg.isIncoming { Spacer(minLength: 48) }
                                    }
                                }
                            }
                            .padding(.horizontal, 8)
                        }

                        HStack(spacing: 8) {
                            TextField("Type SMS message…", text: $draftSms)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { sendCurrentDraft(thread: thread) }
                            Button("Send") { sendCurrentDraft(thread: thread) }
                                .buttonStyle(.borderedProminent)
                                .disabled(draftSms.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .padding(.horizontal, 8)
                    } else {
                        Text("Select a conversation to view messages")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .padding(12)
        .onAppear {
            module.refreshThreads(deviceId: deviceId)
        }
    }

    private func sendCurrentDraft(thread: SmsThreadItem) {
        guard let address = thread.addresses.first else { return }
        let body = draftSms.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        module.sendSms(
            deviceId: deviceId,
            address: address,
            body: body,
            threadId: thread.threadId,
            simSlot: module.selectedSimSlot
        )
        draftSms = ""
    }
}
