# DroidLink v2.5.0 System Architecture

DroidLink is a **zero-cloud, local-first continuity ecosystem** connecting **Android (12–15)**, **macOS (14+ Apple Silicon)**, and **iOS (16+ iPhone & iPad)** over LAN Wi-Fi and USB-C (`adb forward`). All control signaling, media streams, and file transfers are authenticated by hardware-backed **Mutual-TLS 1.3** and structured using **`protocolVersion: 2`**.

---

## 1. High-Level Topology

```
┌────────────────────────────────────────────────────────────────────────────┐
│                              LOCAL LAN / USB                               │
│                                                                            │
│  ┌─────────────────────────┐          mTLS 1.3 WSS (:47921 / USB :47931)   │
│  │  Android App (Kotlin)   │◄──────────────────────────────────────────►┐  │
│  │  • Jetpack Compose M3   │          mTLS 1.3 6-Stream TCP             │  │
│  │  • AndroidKeyStore P256 │◄────────── (:47922 / USB :47932) ─────────►┤  │
│  │  • Room Chunk Bitmap    │                                            │  │
│  │  • CameraX H.264 / PCM  │          BLE 15m Rotating HMAC Beacons     │  │
│  │  • Glance Home Widget   │◄ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─►┤  │
│  └─────────────────────────┘                                            │  │
│                                                                         ▼  │
│  ┌─────────────────────────┐          ┌──────────────────────────────────┐ │
│  │  iOS App (SwiftUI)      │          │  macOS Host (SwiftUI + AppKit)   │ │
│  │  • Shared DroidLinkCore │◄────────►│  • Shared DroidLinkCore SwiftPM  │ │
│  │  • Share Extension      │  mTLS +  │  • Network.framework mTLS Server │ │
│  │  • App Group Spool      │   BLE    │  • CMIO Camera System Extension  │ │
│  │  • BGProcessingTask     │          │  • CoreAudio HAL Virtual Mic (.c)│ │
│  └─────────────────────────┘          │  • ScreenCaptureKit Reverse Audio│ │
│                                       │  • Local Web Companion (:47980)  │ │
│                                       └──────────────────────────────────┘ │
└────────────────────────────────────────────────────────────────────────────┘
```

---

## 2. Protocol v2 (`protocolVersion: 2`)

Defined canonically in `protocol/protocol-spec-v2.json` and mirrored across `ProtocolV2.kt` (Android) and `DroidLinkCore/Sources/DroidLinkCore/Protocol/` (macOS & iOS).

### Envelope Structure
Every control-plane WebSocket frame on port `47921` (Wi-Fi) or `47931` (USB ADB loopback) uses a versioned JSON envelope:

```json
{
  "protocolVersion": 2,
  "id": "uuid-v4",
  "type": "transfer_offer | chunk_ack | proximity_unlock_challenge | focus_sync | trackpad_event | ...",
  "timestampMs": 1734139200000,
  "deviceId": "peer-fingerprint-prefix",
  "payload": {}
}
```

### Transport & Discovery Ports

| Port / Service | Protocol | Direction | Purpose |
|---|---|---|---|
| `_droidlink._tcp` | Bonjour / Android NSD (mDNS) | Multicast LAN | Zero-config peer discovery & capability advertisement |
| `47923` | UDP Broadcast | LAN Subnet | Discovery fallback when Wi-Fi routers drop mDNS multicast |
| `47921` | Mutual-TLS 1.3 WebSocket | Bidirectional | `protocolVersion: 2` control plane (auth, notifications, calls, trackpad, clipboard, notes, DND, A/V signaling) |
| `47922` | Mutual-TLS 1.3 TCP | Striped (1–6 sockets) | Parallel chunked file, folder, screenshot, and photo backup data plane |
| `47931` | Mutual-TLS 1.3 WebSocket | USB Loopback | `127.0.0.1:47931` via `adb forward` (auto-prioritized over Wi-Fi) |
| `47932` | Mutual-TLS 1.3 TCP | USB Loopback | `127.0.0.1:47932` via `adb forward` for wired gigabit-class transfers |
| `47980` | Local HTTP + Session Token | LAN Browser | Web Companion portal for zero-install browser file/clipboard sharing |

### Dual-Engine Auto-Reconnect
`AutoReconnectEngine` (on Android, macOS, and `DroidLinkCore`) monitors:
1. Active USB-C `adb forward` availability (`127.0.0.1:47931` / `47932`),
2. Bonjour/NSD `_droidlink._tcp` updates and UDP `47923` beacons,
3. Network interface transitions (`ConnectivityManager` / `NWPathMonitor`).

It seamlessly prioritizes wired USB over Wi-Fi, fails over to LAN Wi-Fi upon cable unplug without dropping queued transfers, and applies bounded exponential backoff (`2s → 4s → 8s`).

---

## 3. Multi-Mac mTLS Certificate Pinning & Pairing

DroidLink v2.5.0 supports pairing a single phone with **multiple Macs** (e.g., `Home Mac` and `Office Mac`) with strict per-host cryptographic isolation:

1. **Hardware-Backed Identity (`ECDSA P-256`):**
   - **Android:** Generated inside `AndroidKeyStore` (`IdentityStore.kt`), never exported in plaintext.
   - **macOS & iOS:** Generated and persisted in the platform Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) via `DroidLinkCore/Security`.
2. **Out-of-Band `dl2://` QR Pairing & 6-Digit SAS:**
   - QR codes encode the host's LAN addresses, port, 64-character uppercase `SHA-256` DER certificate fingerprint (`fp`), and a single-use 24-character pairing token (`token`).
   - During the handshake, both endpoints inspect the live TLS peer certificate (`needClientAuth = true`) and verify `HMAC-SHA256(token, clientFp + ":" + serverFp)` before persisting the trust record.
   - Without QR, Bonjour discovery computes a deterministic 6-digit Short Authentication String (`SHA256(min(fpA, fpB) + ":" + max(fpA, fpB)) mod 1_000_000`) requiring explicit confirmation on both screens.
3. **Multi-Mac Profile Isolation:**
   - Each paired Mac maintains its own pinned `SHA-256` fingerprint, pairwise BLE rotating-beacon key, last-known LAN endpoint, and transfer/clipboard routing preference.
   - Switching profiles in the UI (`Home Mac` ↔ `Office Mac`) cleanly closes the active control socket and attaches to the target host's pinned mTLS session.

---

## 4. BLE Proximity Engine: RSSI EMA, Hysteresis & Biometric Auto-Unlock

Located in `DroidLinkCore/Sources/DroidLinkCore/Proximity/` and Android's `BleProximityEngine`:

### Anti-Tracking Rotating Beacons
- Paired devices share a 256-bit pairwise BLE beacon secret derived during mTLS pairing.
- Every **15 minutes** (time-bucket epoch), the advertised BLE service data rotates using `Truncate64(HMAC-SHA256(bleSecret, epoch))`.
- Only paired peers holding `bleSecret` can recognize the beacon (checked across `[epoch - 1, epoch, epoch + 1]` for clock skew tolerance). Unpaired BLE scanners cannot correlate or track the device.

### RSSI Filtering & Hysteresis State Machine
Raw BLE RSSI fluctuates due to multipath interference. DroidLink applies an **Exponential Moving Average (EMA)** (`alpha = 0.25`) plus dwell-time hysteresis:

| State / Feature | Trigger Condition | Hysteresis / Reset Guard |
|---|---|---|
| **Chipkao-Transfer ("Ready • Tap to Send")** | Smoothed RSSI `> -52 dBm` (~0.3–0.5m) held for `>= 1.5s` | Clears when RSSI drops below `-64 dBm` (12 dB deadband) |
| **Walk-Away Auto-Lock** | Smoothed RSSI `< -82 dBm` (or beacon lost) sustained for `>= 12s` | Aborts countdown if signal recovers `> -74 dBm` |
| **Biometric-Gated Auto-Unlock** | Approaching Mac with smoothed RSSI `> -62 dBm` (20 dB gap above lock threshold) | Mac sends a **single-use 32-byte nonce** (TTL `30s`) over mTLS; Android requires hardware `BiometricPrompt` confirmation before signing the nonce with its `AndroidKeyStore` ECDSA P-256 key |

---

## 5. Parallel Multi-Stream SHA-256 Chunked Transfer Engine

Engineered to saturate 5GHz Wi-Fi and USB-C links while surviving transient drops:

1. **Adaptive Stream Striping (`1–6` Concurrent mTLS TCP Streams):**
   - Files above the striping threshold are partitioned into fixed-size chunks (`1 MB` default; `128 KB` for small files/folders).
   - Up to **6 parallel mTLS TCP workers (`S1`–`S6`)** pull chunk ranges concurrently over port `47922` / `47932`.
2. **Crash-Safe Resume Bitmap:**
   - **Android:** Persists transfer metadata and verified chunk bitmaps in **Room** (`TransferStateEntity`).
   - **macOS & iOS:** Persists transfer manifests and chunk bitmaps in **SQLite3** (`DroidLinkCore/Transfer`).
   - Pausing or losing Wi-Fi mid-transfer resumes strictly from unacknowledged chunks when reconnected.
3. **Two-Tier Integrity & Safety:**
   - Each chunk carries an inline digest; upon final chunk assembly, the receiver computes the full-file **`SHA-256`** digest over the `.part` file before atomic rename into `~/Downloads/DroidLink` (with `O_EXCL` collision numbering and `LSQuarantineTypeOtherDownload` on macOS).
   - Mismatched digests automatically re-request corrupted chunks or discard the `.part` file.

---

## 6. Native macOS A/V Extensions (Zero Third-Party Drivers)

### CoreMediaIO Virtual Camera Extension (`com.droidlink.macos.camera-extension`)
- **Location:** `macos/Sources/DroidLinkCameraExtension/` (`DroidLinkCameraProvider.swift`, `SharedFrameIPC.swift`, `main.swift`).
- **Pipeline:**
  1. Android captures `1080p` frames via CameraX and encodes hardware **H.264 Annex-B** via `MediaCodec` (NV12 input).
  2. macOS host decodes H.264 with hardware `VTDecompressionSession` (VideoToolbox) into `CVPixelBuffer` (`420v` / `BGRA`).
  3. Frames are written into a lock-free double-buffered shared memory ring (`SharedFrameIPC`) read directly by the sandboxed `CMIOExtensionProvider` system extension.
  4. Zoom, Google Meet, Microsoft Teams, OBS, and Photo Booth enumerate **"DroidLink Virtual Camera"** natively.

### CoreAudio HAL Virtual Microphone (`DroidLinkAudio.driver`)
- **Location:** `macos/Sources/DroidLinkAudioDriver/` (`DroidLinkAudioDriver.c`, `DroidLinkAudioSharedRing.h`, `Info.plist`).
- **Pipeline:**
  1. Compiled as a native C11 `AudioServerPlugIn` bundle (`clang -O2 -std=c11 -bundle`) and embedded inside `DroidLink.app/Contents/Library/Audio/DroidLinkAudio.driver`.
  2. Android streams 48 kHz mono/stereo PCM frames over the encrypted channel into the macOS host.
  3. The host writes samples into a POSIX shared-memory lock-free ring buffer (`DroidLinkAudioSharedRing.h`) consumed in real time by `coreaudiod`'s `DoIOOperation` callback — zero external drivers (no BlackHole) required.

### Reverse Audio Streaming (Mac → Phone)
- Uses macOS **`ScreenCaptureKit`** configured for **audio-only capture** (`capturesAudio = true`, video output disabled) to capture system output at 48 kHz and stream low-latency PCM/Opus frames to Android's `AudioTrack` (`USAGE_MEDIA`), allowing users to listen to Mac audio on phone speakers or earphones.

---

## 7. Shared `DroidLinkCore` Swift Package Architecture

Both **macOS (`macos/Package.swift`)** and **iOS (`ios/project.yml`)** depend on the local Swift Package at `DroidLinkCore/`:

```text
DroidLinkCore/Sources/DroidLinkCore/
├── IPC/           # App Group & extension spooling manifests (iOS/macOS Share Extensions)
├── Pairing/       # dl2:// QR URI parser, SAS calculator, Multi-Mac profile store
├── Productivity/  # Universal Clipboard, Quick Notes CRDT/LWW sync, DND/Focus models
├── Protocol/      # Protocol v2 Codable envelopes & version negotiation
├── Proximity/     # Rotating BLE beacon crypto, RSSI EMA filter, Auto-Lock hysteresis FSM
├── Security/      # ECDSA P-256 Keychain identity, mTLS trust evaluator, nonce verifier
├── Transfer/      # 6-stream parallel chunk scheduler, SHA-256 verifier, SQLite3 bitmap store
└── Transport/     # Network.framework mTLS client/server framing & AutoReconnectEngine
```

All core protocol, security, proximity, pairing, and transfer invariants are covered by platform-independent unit tests (`cd DroidLinkCore && swift test`) alongside macOS (`cd macos && swift test`) and Android JVM unit tests (`cd android && ./gradlew testDebugUnitTest`).
