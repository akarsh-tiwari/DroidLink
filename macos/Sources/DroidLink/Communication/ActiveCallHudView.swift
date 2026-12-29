// Built with DroidLink by Vaibhav Tripathi.

#if canImport(AppKit)
import AppKit
#endif
import DroidLinkCore
import Foundation
import SwiftUI

/// `[FEAT-3]` Floating Obsidian-Slate / Alabaster Active Call HUD with contact avatar lookup,
/// dual-SIM picker, Bluetooth HFP / mTLS audio route switcher, expandable DTMF keypad,
/// and Answer / Decline / Mute / End controls.
public struct ActiveCallHudView: View {
    @ObservedObject private var smsAndCall: SmsAndCallModule
    @ObservedObject private var audioHelper: CallAudioAndHfpHelper
    private let deviceId: String
    private let peerName: String

    @State private var showKeypad: Bool = false
    @State private var elapsedSeconds: Int = 0
    @State private var durationTask: Task<Void, Never>?

    private let dtmfRows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        ["*", "0", "#"]
    ]

    public init(
        smsAndCall: SmsAndCallModule,
        audioHelper: CallAudioAndHfpHelper,
        deviceId: String,
        peerName: String = "Android Phone"
    ) {
        self.smsAndCall = smsAndCall
        self.audioHelper = audioHelper
        self.deviceId = deviceId
        self.peerName = peerName
    }

    private var activeCall: CallStatePayload? {
        smsAndCall.activeCallByDevice[deviceId]
    }

    public var body: some View {
        if let call = activeCall {
            let avatar = audioHelper.avatar(for: call.contactName, phoneNumber: call.phoneNumber)
            VStack(spacing: 12) {
                // Header: Avatar + Caller Info + SIM Picker
                HStack(spacing: 12) {
                    contactAvatarView(avatar)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(call.contactName ?? call.phoneNumber)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                            ContinuityStatusPill(
                                title: call.state == "ringing" ? "Incoming" : formattedDuration(elapsedSeconds),
                                tint: call.state == "ringing" ? ContinuityTheme.emerald : ContinuityTheme.skyBlue,
                                pulsed: true
                            )
                        }
                        Text(call.phoneNumber)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Picker("SIM", selection: $smsAndCall.selectedSimSlot) {
                        Text("Auto").tag(Optional<Int>.none)
                        Text("SIM 1").tag(Optional<Int>.some(0))
                        Text("SIM 2").tag(Optional<Int>.some(1))
                    }
                    .pickerStyle(.menu)
                    .frame(width: 78)
                    .help("Select SIM slot for call actions")
                }

                // Audio Route Bar (Bluetooth HFP Auto-Connect + Low-Latency mTLS Audio Fallback)
                HStack(spacing: 6) {
                    ForEach(CallAudioRouteKind.allCases) { route in
                        let selected = audioHelper.activeRoute == route
                        Button {
                            if route == .bluetoothHfp {
                                _ = audioHelper.autoConnectHfpOrFallback(
                                    callId: call.callId,
                                    deviceId: deviceId,
                                    preferredPhoneName: peerName
                                )
                            } else {
                                audioHelper.selectAudioRoute(route, callId: call.callId, deviceId: deviceId)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: route.sfSymbol)
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(route.displayName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(selected ? ContinuityTheme.skyBlue.opacity(0.22) : ContinuityTheme.elevatedSurface)
                            )
                            .overlay(
                                Capsule().strokeBorder(selected ? ContinuityTheme.skyBlue : ContinuityTheme.hairlineBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Route call audio to \(route.displayName)")
                    }
                }

                if let status = audioHelper.lastRouteStatusMessage {
                    Text(status)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Expandable DTMF Keypad
                if showKeypad {
                    VStack(spacing: 6) {
                        if !audioHelper.sentDtmfDigits.isEmpty {
                            Text(audioHelper.sentDtmfDigits)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(ContinuityTheme.skyBlue)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.horizontal, 6)
                        }
                        ForEach(dtmfRows, id: \.self) { row in
                            HStack(spacing: 8) {
                                ForEach(row, id: \.self) { digit in
                                    Button {
                                        audioHelper.sendDtmfDigit(digit, callId: call.callId, deviceId: deviceId)
                                    } label: {
                                        Text(digit)
                                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .background(RoundedRectangle(cornerRadius: 8).fill(ContinuityTheme.elevatedSurface))
                                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("DTMF \(digit)")
                                }
                            }
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(ContinuityTheme.canvas.opacity(0.65)))
                }

                // Primary Call Controls
                HStack(spacing: 10) {
                    if call.state == "ringing" {
                        Button {
                            smsAndCall.declineCall(deviceId: deviceId, callId: call.callId)
                        } label: {
                            Label("Decline", systemImage: "phone.down.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.crimson)

                        Button {
                            smsAndCall.answerCall(deviceId: deviceId, callId: call.callId)
                            _ = audioHelper.autoConnectHfpOrFallback(
                                callId: call.callId,
                                deviceId: deviceId,
                                preferredPhoneName: peerName
                            )
                        } label: {
                            Label("Answer", systemImage: "phone.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.emerald)
                    } else {
                        Button {
                            smsAndCall.setCallMuted(deviceId: deviceId, muted: !call.isMuted)
                        } label: {
                            Label(call.isMuted ? "Unmute" : "Mute", systemImage: call.isMuted ? "mic.slash.fill" : "mic.fill")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            showKeypad.toggle()
                        } label: {
                            Label("Keypad", systemImage: "circle.grid.3x3.fill")
                        }
                        .buttonStyle(.bordered)

                        Spacer()

                        Button {
                            smsAndCall.endCall(deviceId: deviceId, callId: call.callId)
                        } label: {
                            Label("End", systemImage: "phone.down.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ContinuityTheme.crimson)
                    }
                }
            }
            .padding(14)
            .frame(width: 356)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ContinuityTheme.cardSurface))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(ContinuityTheme.hairlineBorder, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.32), radius: 18, x: 0, y: 10)
            .onAppear { syncDurationTicker(for: call) }
            .onChange(of: call.state) { _, _ in syncDurationTicker(for: call) }
            .onDisappear {
                durationTask?.cancel()
                durationTask = nil
            }
        }
    }

    @ViewBuilder
    private func contactAvatarView(_ info: ContactAvatarInfo) -> some View {
        #if canImport(AppKit)
        if let data = info.thumbnailData, let nsImage = NSImage(data: data) {
            Image(nsImage: nsImage)
                .resizable()
                .scaledToFill()
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(ContinuityTheme.emerald.opacity(0.6), lineWidth: 1.5))
        } else {
            monogramCircle(info)
        }
        #else
        monogramCircle(info)
        #endif
    }

    private func monogramCircle(_ info: ContactAvatarInfo) -> some View {
        let tints: [Color] = [
            ContinuityTheme.emerald,
            ContinuityTheme.skyBlue,
            ContinuityTheme.amber,
            Color.purple,
            Color.indigo
        ]
        let tint = tints[info.accentPaletteIndex % tints.count]
        return ZStack {
            Circle().fill(tint.opacity(0.24))
            Circle().strokeBorder(tint.opacity(0.65), lineWidth: 1.5)
            Text(info.initials)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
        }
        .frame(width: 44, height: 44)
    }

    private func syncDurationTicker(for call: CallStatePayload) {
        durationTask?.cancel()
        durationTask = nil
        guard call.state == "offhook" else {
            elapsedSeconds = 0
            return
        }
        let startMs = call.startedAt ?? Int64(Date().timeIntervalSince1970 * 1000)
        durationTask = Task { @MainActor in
            while !Task.isCancelled {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                elapsedSeconds = max(0, Int((nowMs - startMs) / 1000))
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func formattedDuration(_ totalSeconds: Int) -> String {
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

#if canImport(AppKit)
/// Floating, non-stealing `NSPanel` controller presenting `ActiveCallHudView` during ringing/active calls.
@MainActor
public final class ActiveCallHudPanelController {
    public static let shared = ActiveCallHudPanelController()

    private var panel: NSPanel?

    private init() {}

    public func present(
        smsAndCall: SmsAndCallModule,
        audioHelper: CallAudioAndHfpHelper,
        deviceId: String,
        peerName: String
    ) {
        let rootView = ActiveCallHudView(
            smsAndCall: smsAndCall,
            audioHelper: audioHelper,
            deviceId: deviceId,
            peerName: peerName
        )
        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 372, height: 196),
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.hasShadow = false
            p.isMovableByWindowBackground = true
            panel = p
        }
        guard let panel else { return }
        let hosting = NSHostingView(rootView: rootView)
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let origin = NSPoint(
                x: visible.maxX - panel.frame.width - 18,
                y: visible.maxY - panel.frame.height - 18
            )
            panel.setFrameOrigin(origin)
        }
        panel.orderFrontRegardless()
    }

    public func dismiss() {
        panel?.orderOut(nil)
    }
}
#endif
