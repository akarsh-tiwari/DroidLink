// Built with DroidLink by Vaibhav Tripathi.

import Combine
import DroidLinkCore
import Foundation

#if os(iOS) && canImport(AVFoundation)
import AVFoundation

public enum IOSWebcamLens: String, CaseIterable, Identifiable, Sendable {
    case wide = "back"
    case ultrawide = "ultrawide"
    case front = "front"

    public var id: String { rawValue }

    public var position: AVCaptureDevice.Position {
        self == .front ? .front : .back
    }

    public var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .wide, .front: return .builtInWideAngleCamera
        case .ultrawide: return .builtInUltraWideCamera
        }
    }

    public var isRear: Bool { self != .front }

    public static func fromWire(_ raw: String?) -> IOSWebcamLens {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ultrawide", "ultra_wide", "ultra-wide", "0.5x":
            return .ultrawide
        case "front", "selfie":
            return .front
        default:
            return .wide
        }
    }
}

public struct IOSWebcamControlSnapshot: Equatable, Sendable {
    public let sessionId: String
    public let lens: IOSWebcamLens
    public let zoomRatio: Double
    public let minZoomRatio: Double
    public let maxZoomRatio: Double
    public let torchEnabled: Bool
    public let portraitBlurEnabled: Bool
    public let supportedLenses: [IOSWebcamLens]

    public init(
        sessionId: String = "",
        lens: IOSWebcamLens = .wide,
        zoomRatio: Double = 1.0,
        minZoomRatio: Double = 1.0,
        maxZoomRatio: Double = 4.0,
        torchEnabled: Bool = false,
        portraitBlurEnabled: Bool = false,
        supportedLenses: [IOSWebcamLens] = [.wide, .front]
    ) {
        self.sessionId = sessionId
        self.lens = lens
        self.zoomRatio = zoomRatio
        self.minZoomRatio = minZoomRatio
        self.maxZoomRatio = maxZoomRatio
        self.torchEnabled = torchEnabled
        self.portraitBlurEnabled = portraitBlurEnabled
        self.supportedLenses = supportedLenses
    }
}

public enum IOSWebcamControlClamper {
    public static let minSupportedZoom: Double = 1.0
    public static let maxSupportedZoom: Double = 4.0

    public static func clampZoom(
        _ requested: Double,
        deviceMin: Double = minSupportedZoom,
        deviceMax: Double = maxSupportedZoom
    ) -> Double {
        guard requested.isFinite else { return minSupportedZoom }
        let lower = max(minSupportedZoom, deviceMin.isFinite ? deviceMin : minSupportedZoom)
        let upper = max(lower, min(maxSupportedZoom, deviceMax.isFinite ? deviceMax : maxSupportedZoom))
        return min(max(requested, lower), upper)
    }

    public static func resolveLens(
        _ requested: IOSWebcamLens,
        supported: [IOSWebcamLens]
    ) -> IOSWebcamLens {
        if supported.contains(requested) {
            return requested
        }
        return supported.first ?? .wide
    }

    public static func resolveTorch(
        requested: Bool,
        lens: IOSWebcamLens,
        hasTorchHardware: Bool
    ) -> Bool {
        lens.isRear && hasTorchHardware && requested
    }
}

/// `[FEAT-20]` iOS-side handler for authenticated Mac-initiated live webcam controls:
/// lens switching (`Wide` / `Ultrawide` / `Front`), clamped `videoZoomFactor` (`1.0x–4.0x`),
/// rear-only torch toggle, and software/portrait background blur state without dropping the stream.
@MainActor
public final class IOSWebcamControlHandler: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var snapshot: IOSWebcamControlSnapshot = IOSWebcamControlSnapshot()

    public let handledTypes: Set<MessageType> = [
        .webcamControlUpdate
    ]

    private weak var router: DroidLinkTransportRouter?
    private weak var cameraService: IOSCameraStreamService?

    public init(cameraService: IOSCameraStreamService? = nil) {
        self.cameraService = cameraService
        if let cameraService {
            self.snapshot = cameraService.currentLiveControlSnapshot()
        }
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func attachCameraService(_ service: IOSCameraStreamService) {
        self.cameraService = service
        self.snapshot = service.currentLiveControlSnapshot()
    }

    public func handle(envelope: RawWireEnvelope) async {
        guard envelope.type == .webcamControlUpdate,
              let update = try? envelope.decodePayload(WebcamControlUpdatePayload.self) else {
            return
        }
        let applied = apply(update: update)
        await publishStateAck(applied, toDeviceId: envelope.deviceId)
    }

    @discardableResult
    public func apply(update: WebcamControlUpdatePayload) -> IOSWebcamControlSnapshot {
        let current = cameraService?.currentLiveControlSnapshot() ?? snapshot
        let supported = current.supportedLenses.isEmpty ? [.wide, .front] : current.supportedLenses

        let requestedLens = update.cameraFacing.map { IOSWebcamLens.fromWire($0) } ?? current.lens
        let resolvedLens = IOSWebcamControlClamper.resolveLens(requestedLens, supported: supported)

        let targetZoom = IOSWebcamControlClamper.clampZoom(
            update.zoomRatio ?? current.zoomRatio,
            deviceMin: 1.0,
            deviceMax: current.maxZoomRatio
        )

        let requestedTorch = update.torchEnabled ?? current.torchEnabled
        let targetBlur = update.portraitBlur ?? current.portraitBlurEnabled

        if let cameraService {
            let applied = cameraService.applyLiveWebcamControl(
                sessionId: update.sessionId,
                lens: resolvedLens,
                zoomRatio: targetZoom,
                torchEnabled: requestedTorch,
                portraitBlurEnabled: targetBlur
            )
            snapshot = applied
            return applied
        }

        let fallback = IOSWebcamControlSnapshot(
            sessionId: update.sessionId,
            lens: resolvedLens,
            zoomRatio: targetZoom,
            minZoomRatio: supported.contains(.ultrawide) ? 0.5 : 1.0,
            maxZoomRatio: current.maxZoomRatio,
            torchEnabled: IOSWebcamControlClamper.resolveTorch(
                requested: requestedTorch,
                lens: resolvedLens,
                hasTorchHardware: resolvedLens.isRear
            ),
            portraitBlurEnabled: targetBlur,
            supportedLenses: supported
        )
        snapshot = fallback
        return fallback
    }

    public func publishCurrentState(toDeviceId: String? = nil) async {
        let current = cameraService?.currentLiveControlSnapshot() ?? snapshot
        snapshot = current
        await publishStateAck(current, toDeviceId: toDeviceId)
    }

    private func publishStateAck(_ state: IOSWebcamControlSnapshot, toDeviceId: String?) async {
        let payload = WebcamControlStatePayload(
            sessionId: state.sessionId,
            cameraFacing: state.lens.rawValue,
            zoomRatio: state.zoomRatio,
            minZoomRatio: state.supportedLenses.contains(.ultrawide) ? 0.5 : 1.0,
            maxZoomRatio: state.maxZoomRatio,
            exposureBias: 0.0,
            torchEnabled: state.torchEnabled,
            autoFraming: false,
            portraitBlur: state.portraitBlurEnabled,
            studioLight: false,
            micGainDb: 0.0,
            noiseSuppression: true
        )
        try? await router?.send(
            type: .webcamControlState,
            payload: payload,
            toDeviceId: toDeviceId
        )
    }
}
#endif
