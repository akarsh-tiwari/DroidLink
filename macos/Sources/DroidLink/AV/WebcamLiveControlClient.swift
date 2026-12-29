// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

/// Supported camera lenses for Mac-side Live Webcam Controls (`[FEAT-20]`).
public enum WebcamLensOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case wide = "wide"
    case ultrawide = "ultrawide"
    case front = "front"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .wide: return "Wide"
        case .ultrawide: return "Ultrawide"
        case .front: return "Front"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .wide: return "camera.aperture"
        case .ultrawide: return "camera.metering.matrix"
        case .front: return "person.crop.rectangle"
        }
    }

    /// Maps legacy (`"back"` / `"front"`) and v3.1.0 (`"wide"` / `"ultrawide"` / `"front"`) wire strings.
    public static func fromWire(_ raw: String?) -> WebcamLensOption {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ultrawide", "ultra_wide", "ultra-wide", "back_ultrawide":
            return .ultrawide
        case "front", "selfie":
            return .front
        default:
            return .wide
        }
    }
}

/// Deterministic clamping & lens-resolution helpers shared by UI and unit tests.
public enum WebcamControlClamper {
    public static let minSupportedZoom: Double = 1.0
    public static let maxSupportedZoom: Double = 4.0

    /// Clamps requested digital zoom strictly into `[max(1.0, deviceMin), min(4.0, deviceMax)]`.
    public static func clampZoom(
        _ requested: Double,
        deviceMin: Double = minSupportedZoom,
        deviceMax: Double = maxSupportedZoom
    ) -> Double {
        let lowerBound = max(minSupportedZoom, deviceMin.isFinite ? deviceMin : minSupportedZoom)
        let upperCandidate = deviceMax.isFinite ? deviceMax : maxSupportedZoom
        let upperBound = max(lowerBound, min(maxSupportedZoom, upperCandidate))
        guard requested.isFinite else { return lowerBound }
        let clamped = min(upperBound, max(lowerBound, requested))
        return (clamped * 100.0).rounded() / 100.0
    }

    /// Resolves a requested lens against the peer's live supported-lens list with graceful fallback.
    public static func resolveLens(
        _ requested: WebcamLensOption,
        supported: [WebcamLensOption]
    ) -> WebcamLensOption {
        let effectiveSupported = supported.isEmpty ? [.wide, .front] : supported
        if effectiveSupported.contains(requested) {
            return requested
        }
        if requested == .ultrawide, effectiveSupported.contains(.wide) {
            return .wide
        }
        return effectiveSupported.first ?? .wide
    }

    /// Rear cameras only: front-facing camera never enables hardware torch/flash.
    public static func resolveTorch(requested: Bool, lens: WebcamLensOption) -> Bool {
        lens == .front ? false : requested
    }

    /// Infers supported lenses from a `WebcamControlStatePayload` without breaking wire compatibility.
    public static func inferSupportedLenses(from state: WebcamControlStatePayload) -> [WebcamLensOption] {
        var lenses: [WebcamLensOption] = [.wide]
        let reportedLens = WebcamLensOption.fromWire(state.cameraFacing)
        if state.minZoomRatio < 0.85 || reportedLens == .ultrawide {
            lenses.append(.ultrawide)
        }
        lenses.append(.front)
        return lenses
    }
}

/// Live acknowledged + desired webcam control state shown in macOS Mirror & AV UI.
public struct WebcamLiveControlSnapshot: Equatable, Sendable {
    public var sessionId: String
    public var activeLens: WebcamLensOption
    public var supportedLenses: [WebcamLensOption]
    public var zoomRatio: Double
    public var minZoomRatio: Double
    public var maxZoomRatio: Double
    public var torchEnabled: Bool
    public var backgroundBlurEnabled: Bool
    public var isWebcamActive: Bool
    public var lastAckAtMs: Int64

    public init(
        sessionId: String = "webcam-live",
        activeLens: WebcamLensOption = .wide,
        supportedLenses: [WebcamLensOption] = [.wide, .ultrawide, .front],
        zoomRatio: Double = 1.0,
        minZoomRatio: Double = WebcamControlClamper.minSupportedZoom,
        maxZoomRatio: Double = WebcamControlClamper.maxSupportedZoom,
        torchEnabled: Bool = false,
        backgroundBlurEnabled: Bool = false,
        isWebcamActive: Bool = false,
        lastAckAtMs: Int64 = 0
    ) {
        self.sessionId = sessionId
        self.activeLens = activeLens
        self.supportedLenses = supportedLenses.isEmpty ? [.wide, .front] : supportedLenses
        self.minZoomRatio = max(WebcamControlClamper.minSupportedZoom, minZoomRatio)
        self.maxZoomRatio = max(self.minZoomRatio, min(WebcamControlClamper.maxSupportedZoom, maxZoomRatio))
        self.zoomRatio = WebcamControlClamper.clampZoom(zoomRatio, deviceMin: self.minZoomRatio, deviceMax: self.maxZoomRatio)
        self.torchEnabled = WebcamControlClamper.resolveTorch(requested: torchEnabled, lens: activeLens)
        self.backgroundBlurEnabled = backgroundBlurEnabled
        self.isWebcamActive = isWebcamActive
        self.lastAckAtMs = lastAckAtMs
    }

    public var supportsTorch: Bool {
        activeLens != .front
    }
}

/// `[FEAT-20]` Mac-Side Live Webcam Control Client.
///
/// Sends authenticated Protocol V2 `webcam_control_update` envelopes for lens switching
/// (`Wide` / `Ultrawide` / `Front`), digital zoom (`1.0x–4.0x` clamped), flash/torch toggle,
/// and software background blur toggle while Virtual Webcam is active, and reflects live
/// `webcam_control_state` acknowledgments from Android/iOS.
@MainActor
public final class WebcamLiveControlClient: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var snapshot: WebcamLiveControlSnapshot = WebcamLiveControlSnapshot()
    @Published public private(set) var lastStatusNote: String?

    public let handledTypes: Set<MessageType> = [
        .webcamControlState
    ]

    public var targetDeviceIdProvider: () -> String? = { nil }
    public var onSnapshotChanged: ((WebcamLiveControlSnapshot) -> Void)?

    private weak var router: DroidLinkTransportRouter?

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func setWebcamActive(_ active: Bool, sessionId: String? = nil) {
        var next = snapshot
        next.isWebcamActive = active
        if let sessionId, !sessionId.isEmpty {
            next.sessionId = sessionId
        }
        if !active {
            next.torchEnabled = false
        }
        snapshot = next
        onSnapshotChanged?(next)
    }

    public func updateSupportedLenses(_ lenses: [WebcamLensOption]) {
        let normalized = lenses.isEmpty ? [.wide, .front] : lenses
        var next = snapshot
        next.supportedLenses = normalized
        next.activeLens = WebcamControlClamper.resolveLens(next.activeLens, supported: normalized)
        next.torchEnabled = WebcamControlClamper.resolveTorch(requested: next.torchEnabled, lens: next.activeLens)
        snapshot = next
        onSnapshotChanged?(next)
    }

    @discardableResult
    public func selectLens(_ lens: WebcamLensOption, deviceId: String? = nil) -> WebcamControlUpdatePayload {
        sendControlUpdate(lens: lens, deviceId: deviceId)
    }

    @discardableResult
    public func setZoomRatio(_ zoomRatio: Double, deviceId: String? = nil) -> WebcamControlUpdatePayload {
        sendControlUpdate(zoomRatio: zoomRatio, deviceId: deviceId)
    }

    @discardableResult
    public func setTorchEnabled(_ enabled: Bool, deviceId: String? = nil) -> WebcamControlUpdatePayload {
        sendControlUpdate(torchEnabled: enabled, deviceId: deviceId)
    }

    @discardableResult
    public func setBackgroundBlurEnabled(_ enabled: Bool, deviceId: String? = nil) -> WebcamControlUpdatePayload {
        sendControlUpdate(backgroundBlurEnabled: enabled, deviceId: deviceId)
    }

    @discardableResult
    public func sendControlUpdate(
        lens: WebcamLensOption? = nil,
        zoomRatio: Double? = nil,
        torchEnabled: Bool? = nil,
        backgroundBlurEnabled: Bool? = nil,
        deviceId: String? = nil
    ) -> WebcamControlUpdatePayload {
        var next = snapshot
        if let requestedLens = lens {
            next.activeLens = WebcamControlClamper.resolveLens(requestedLens, supported: next.supportedLenses)
        }
        if let requestedZoom = zoomRatio {
            next.zoomRatio = WebcamControlClamper.clampZoom(
                requestedZoom,
                deviceMin: next.minZoomRatio,
                deviceMax: next.maxZoomRatio
            )
        }
        if let requestedTorch = torchEnabled {
            next.torchEnabled = WebcamControlClamper.resolveTorch(requested: requestedTorch, lens: next.activeLens)
        } else {
            next.torchEnabled = WebcamControlClamper.resolveTorch(requested: next.torchEnabled, lens: next.activeLens)
        }
        if let requestedBlur = backgroundBlurEnabled {
            next.backgroundBlurEnabled = requestedBlur
        }

        snapshot = next
        onSnapshotChanged?(next)

        let payload = WebcamControlUpdatePayload(
            sessionId: next.sessionId,
            cameraFacing: next.activeLens.rawValue,
            zoomRatio: next.zoomRatio,
            torchEnabled: next.torchEnabled,
            portraitBlur: next.backgroundBlurEnabled
        )

        let resolvedTarget = deviceId ?? targetDeviceIdProvider()
        lastStatusNote = "Applied \(next.activeLens.displayName) · \(String(format: "%.1fx", next.zoomRatio))\(next.backgroundBlurEnabled ? " · Blur" : "")"

        if let router {
            Task {
                try? await router.send(
                    type: .webcamControlUpdate,
                    payload: payload,
                    toDeviceId: resolvedTarget
                )
            }
        }
        return payload
    }

    public func applyRemoteStateAck(_ ack: WebcamControlStatePayload, receivedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        let inferredLenses = WebcamControlClamper.inferSupportedLenses(from: ack)
        let resolvedLens = WebcamControlClamper.resolveLens(
            WebcamLensOption.fromWire(ack.cameraFacing),
            supported: inferredLenses
        )
        let clampedMin = max(WebcamControlClamper.minSupportedZoom, ack.minZoomRatio)
        let clampedMax = max(clampedMin, min(WebcamControlClamper.maxSupportedZoom, ack.maxZoomRatio))
        let clampedZoom = WebcamControlClamper.clampZoom(ack.zoomRatio, deviceMin: clampedMin, deviceMax: clampedMax)

        let next = WebcamLiveControlSnapshot(
            sessionId: ack.sessionId.isEmpty ? snapshot.sessionId : ack.sessionId,
            activeLens: resolvedLens,
            supportedLenses: inferredLenses,
            zoomRatio: clampedZoom,
            minZoomRatio: clampedMin,
            maxZoomRatio: clampedMax,
            torchEnabled: WebcamControlClamper.resolveTorch(requested: ack.torchEnabled, lens: resolvedLens),
            backgroundBlurEnabled: ack.portraitBlur,
            isWebcamActive: snapshot.isWebcamActive,
            lastAckAtMs: receivedAtMs
        )
        snapshot = next
        lastStatusNote = "Synced \(next.activeLens.displayName) · \(String(format: "%.1fx", next.zoomRatio)) (\(inferredLenses.map(\.displayName).joined(separator: "/")))"
        onSnapshotChanged?(next)
    }

    public func handle(envelope: RawWireEnvelope) async {
        guard envelope.type == .webcamControlState,
              let ack = try? envelope.decodePayload(WebcamControlStatePayload.self) else {
            return
        }
        applyRemoteStateAck(ack)
    }
}

#if canImport(SwiftUI)
/// Compact SwiftUI control bar wired into the Mirror & AV Studio Controls bento card.
public struct WebcamLiveControlPanelView: View {
    @ObservedObject private var client: WebcamLiveControlClient
    private let deviceId: String

    public init(client: WebcamLiveControlClient, deviceId: String) {
        self.client = client
        self.deviceId = deviceId
    }

    public var body: some View {
        let state = client.snapshot
        let targetId: String? = deviceId.isEmpty ? nil : deviceId

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("Lens", selection: Binding(
                    get: { state.activeLens },
                    set: { client.selectLens($0, deviceId: targetId) }
                )) {
                    ForEach(state.supportedLenses) { lens in
                        Text(lens.displayName).tag(lens)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityLabel("Webcam lens selector")

                Toggle("Torch", isOn: Binding(
                    get: { state.torchEnabled },
                    set: { client.setTorchEnabled($0, deviceId: targetId) }
                ))
                .toggleStyle(.button)
                .controlSize(.small)
                .disabled(!state.supportsTorch)
                .help(state.supportsTorch ? "Toggle camera flash torch" : "Torch unavailable on front camera")

                Toggle("Blur", isOn: Binding(
                    get: { state.backgroundBlurEnabled },
                    set: { client.setBackgroundBlurEnabled($0, deviceId: targetId) }
                ))
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Toggle on-device software background blur")
            }

            HStack(spacing: 10) {
                Text("Zoom")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { state.zoomRatio },
                        set: { client.setZoomRatio($0, deviceId: targetId) }
                    ),
                    in: state.minZoomRatio...max(state.minZoomRatio + 0.1, state.maxZoomRatio),
                    step: 0.1
                )
                .accessibilityLabel("Webcam digital zoom")
                Text(String(format: "%.1fx", state.zoomRatio))
                    .font(.caption.monospacedDigit())
                    .frame(width: 38, alignment: .trailing)
            }

            if let note = client.lastStatusNote {
                HStack(spacing: 6) {
                    Image(systemName: state.lastAckAtMs > 0 ? "checkmark.circle.fill" : "camera.filters")
                        .font(.caption2)
                        .foregroundStyle(state.lastAckAtMs > 0 ? Color.green : Color.secondary)
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}
#endif
