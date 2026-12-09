import Foundation
import SwiftUI

public struct FindPhoneDeviceStatus: Equatable, Sendable {
    public let ringing: Bool
    public let batteryLevel: Int?
    public let updatedAt: Date
}

/// Triggers max-volume alarm + flashlight strobe + full-screen stop button on Android from Mac,
/// bypassing Android Silent and Do Not Disturb modes.
@MainActor
public final class FindMyPhoneModule: ObservableObject, DroidLinkFeatureModule {
    @Published public private(set) var statusByDevice: [String: FindPhoneDeviceStatus] = [:]

    public let handledTypes: Set<MessageType> = [
        .findPhoneAck,
        .findPhoneStop
    ]

    private weak var router: DroidLinkTransportRouter?

    public init(router: DroidLinkTransportRouter? = nil) {
        self.router = router
    }

    public func attach(router: DroidLinkTransportRouter) {
        self.router = router
    }

    public func ringPhone(
        deviceId: String? = nil,
        durationSeconds: Int = 60,
        maxVolume: Bool = true,
        flashTorch: Bool = true,
        message: String? = "Ring triggered from Mac via DroidLink"
    ) {
        Task {
            try? await router?.send(
                type: .findPhoneRing,
                payload: FindPhoneRingPayload(
                    durationSeconds: durationSeconds,
                    maxVolume: maxVolume,
                    flashTorch: flashTorch,
                    message: message
                ),
                toDeviceId: deviceId
            )
        }
    }

    public func stopRinging(deviceId: String? = nil, reason: String = "Stopped from Mac") {
        if let deviceId {
            statusByDevice[deviceId] = FindPhoneDeviceStatus(
                ringing: false,
                batteryLevel: statusByDevice[deviceId]?.batteryLevel,
                updatedAt: Date()
            )
        }
        Task {
            try? await router?.send(
                type: .findPhoneStop,
                payload: FindPhoneStopPayload(reason: reason),
                toDeviceId: deviceId
            )
        }
    }

    public func handle(envelope: RawWireEnvelope) async {
        switch envelope.type {
        case .findPhoneAck:
            guard let ack = try? envelope.decodePayload(FindPhoneAckPayload.self) else { return }
            statusByDevice[envelope.deviceId] = FindPhoneDeviceStatus(
                ringing: ack.ringing,
                batteryLevel: ack.batteryLevel,
                updatedAt: Date()
            )

        case .findPhoneStop:
            let prevBat = statusByDevice[envelope.deviceId]?.batteryLevel
            statusByDevice[envelope.deviceId] = FindPhoneDeviceStatus(
                ringing: false,
                batteryLevel: prevBat,
                updatedAt: Date()
            )

        default:
            break
        }
    }
}

public struct FindMyPhoneControlView: View {
    @ObservedObject private var module: FindMyPhoneModule
    private let deviceId: String
    @State private var flashTorch: Bool = true
    @State private var maxVolume: Bool = true

    public init(module: FindMyPhoneModule, deviceId: String) {
        self.module = module
        self.deviceId = deviceId
    }

    private var isRinging: Bool {
        module.statusByDevice[deviceId]?.ringing == true
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Find My Phone", systemImage: "bell.and.waves.left.and.right.fill")
                    .font(.headline)
                Spacer()
                if isRinging {
                    Text("RINGING")
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.red))
                        .foregroundStyle(.white)
                }
            }

            Toggle("Override Silent / DND at Max Volume", isOn: $maxVolume)
            Toggle("Strobe Rear Flashlight", isOn: $flashTorch)

            HStack(spacing: 10) {
                Button {
                    module.ringPhone(deviceId: deviceId, durationSeconds: 60, maxVolume: maxVolume, flashTorch: flashTorch)
                } label: {
                    Label("Ring Phone Now", systemImage: "speaker.wave.3.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(isRinging)

                if isRinging {
                    Button {
                        module.stopRinging(deviceId: deviceId)
                    } label: {
                        Label("Stop Alarm", systemImage: "stop.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .controlBackgroundColor)))
    }
}
