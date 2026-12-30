# DroidLink `v3.1.0`

> **Your Android. Your iPhone. Your Mac. One Zero-Cloud, Zero-Developer-Options Continuity Ecosystem.**

![Version](https://img.shields.io/badge/version-3.1.0-38BDF8?style=for-the-badge)
![Platforms](https://img.shields.io/badge/Platforms-Android_%E2%80%A2_macOS_%E2%80%A2_iOS-0B0F17?style=for-the-badge)
![Security](https://img.shields.io/badge/Security-mTLS_1.3_%2B_R8-10B981?style=for-the-badge)
![Zero-Dev](https://img.shields.io/badge/Developer_Options-Not_Required-059669?style=for-the-badge)
![License](https://img.shields.io/badge/License-Source--Available_Dual_v1.0-1E293B?style=for-the-badge)

**DroidLink v3.1.0** is a native **Android + macOS + iOS Continuity Ecosystem** created by **Vaibhav Tripathi**. Engineered with **zero cloud servers, zero accounts, zero telemetry, zero required Android Developer Options, and mandatory Mutual-TLS 1.3 across every control, data, webcam, and mirroring port**, DroidLink adds **Mac Remote Desktop & Headless Mac mini Mode (`FEAT-23`)**, an **In-App GitHub Release Notifier & Verified Updater (`FEAT-24`)**, direct **Tailscale/WireGuard Mesh VPN routing**, **Sidecar Extended Display & Universal Control**, **Biometric Mac `sudo`/SSH approvals**, **Smart Eco Power & Privacy Shield**, 60/120 FPS Zero-ADB screen mirroring with internal audio & Finder Drag-and-Drop, Pro 1080p60 CoreMediaIO Virtual Webcam, zero-driver CoreAudio HAL Virtual Microphone with unity-gain `tanh` soft-limiter DSP, 6-stream parallel SHA-256 transfers, BLE `"Chipkao-Transfer"`, and a native SwiftUI iOS companion powered by `DroidLinkCore`.

---

## Table of Contents

1. [20-Feature Cross-Platform Matrix](#20-feature-cross-platform-matrix)
2. [Feature Showcase (20 Visual Previews)](#feature-showcase-20-visual-previews)
3. [System Architecture (Protocol v2 & mTLS 1.3)](#system-architecture-protocol-v2--mtls-13)
4. [Build & Installation Guide](#build--installation-guide)
5. [Permissions & Troubleshooting](#permissions--troubleshooting)
6. [Documentation & Security](#documentation--security)
7. [License, Attribution & Commercial Royalty Terms](#license-attribution--commercial-royalty-terms)

---

## 20-Feature Cross-Platform Matrix

| # | Feature | Android (12–15) | macOS (14+ Apple Silicon) | iOS (16+ iPhone / iPad) | Notes |
|---:|---|:---:|:---:|:---:|---|
| 1 | **Pro Native macOS Virtual Webcam (`:47924` mTLS)** | CameraX H.264 (`1080p60`, Zoom, Focus, Exposure, Torch) | CMIO System Extension | AVFoundation H.264 | Encrypted `"DroidLink Virtual Camera"` in Zoom, Meet, Teams & OBS |
| 2 | **Zero-ADB 60/120 FPS Mirroring & Remote Control (`:47925` mTLS)** | `MediaProjection` + `AccessibilityService` + Internal Audio | Metal `AVSampleBufferDisplayLayer` + Drag & Drop | — *(Android mirror)* | Works with **Developer Options OFF**; optional `scrcpy` fallback |
| 3 | **4-Mode Zero-Dev Multi-Network Engine** | USB Tethering · Wi-Fi/Hotspot QR · VPN · STUN/ICE | Automatic Interface Ranker + STUN | Direct Wi-Fi / VPN | Instant failover with 10s timeouts — never hangs on `"Sending..."` |
| 4 | **Continuity v3 Suite (Handoff, Actions, 2FA, Focus)** | Handoff · Mac Actions · Local 2FA OTP · Focus Timer | Menu Bar Handoff · Concealed 2FA Copy · IOKit Caffeine | Handoff · Actions · Focus | 5m Handoff TTL, 90s ephemeral 2FA, allowlisted Mac controls |
| 5 | **BLE Proximity "Chipkao-Transfer" & Auto-Lock/Unlock** | Zero-Location BLE + `BiometricPrompt` | CoreBluetooth Radar + Hysteresis | CoreBluetooth Radar | Rotating 15m HMAC beacons (`0.3m • Tap to Send`) + nonce unlock |
| 6 | **Parallel 6-Stream Transfer & Smart Folder Sync** | Room Resume Bitmap + SHA-256 Conflict Planner | SQLite3 + mTLS TCP + Finder Share | SQLite3 + Share Extension | Per-stream progress, `SHA-256` delta-dedup & `KEEP_BOTH_RENAMED` |
| 7 | **Native Virtual Mic (Unity-Gain `tanh` DSP)** | 48 kHz PCM + Soft-Limiter | CoreAudio HAL `.driver` (`tanhf`) | 48 kHz PCM Stream | Built-in `DroidLinkAudio.driver` — no BlackHole, zero clipping |
| 8 | **Reverse Audio Streaming (Mac → Phone / iOS)** | Low-Latency `AudioTrack` (`0xD2` UDP) | `ScreenCaptureKit` Audio | `AVAudioEngine` Receiver (`DroidLinkCore`) | Listen to Mac system audio on Android or iPhone/iPad |
| 9 | **Per-App Notification Filter & Rich Inline Actions** | Launcher Rules + `RemoteInput` | Reply / Read / Archive | — *(iOS sandbox)* | Android 13–15 Restricted Settings Helper guides sideload setup |
| 10 | **Mac Dialer, Call Log, Trackpad, Glance Widget & Quick Notes** | Telephony · Trackpad · Glance · Room Notes | Dialpad · `CGEvent` · Web Companion (`:47980` PIN) | Trackpad · Quick Notes · Backup | Complete daily productivity across Android, macOS, and iOS |
| 11 | **Mac Remote Desktop & Headless Mac mini Mode (`FEAT-23`)** | Trackpad / Direct Touch · Display Settings | Virtual Display · Privacy Curtain · Power Assertion | — *(Android client)* | Operate your Mac or headless Mac mini over LAN, USB, or Tailscale/WireGuard |
| 12 | **In-App GitHub Release Notifier & Verified Updater (`FEAT-24`)** | Release Notes · SHA-256 Check · In-Place Install | Public Releases Check · SHA-256 Verification | — *(App Store / TestFlight)* | Zero-telemetry updates; paused automatically in LAN-Only Strict Mode |

---

## Feature Showcase (Visual Previews)

> All 20 showcase previews are rendered from the unified DroidLink Obsidian-Slate design system (`scripts/generate_showcase_assets.py`).

### 1. Core Hardware & Media Continuity

<table>
  <tr>
    <td width="50%">
      <strong>01 · Native macOS Virtual Webcam (CMIO Extension)</strong><br/>
      <img src="docs/assets/features/01-virtual-webcam.png" alt="01 Native macOS Virtual Webcam" width="100%"/>
    </td>
    <td width="50%">
      <strong>09 · Reverse Audio Streaming (Mac → Phone)</strong><br/>
      <img src="docs/assets/features/09-reverse-audio-streaming.png" alt="09 Reverse Audio Streaming" width="100%"/>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>10 · Native Virtual Mic (CoreAudio HAL — No BlackHole)</strong><br/>
      <img src="docs/assets/features/10-native-virtual-mic.png" alt="10 Native Virtual Mic" width="100%"/>
    </td>
    <td width="50%">
      <strong>11 · Low-Battery Alert (&lt;15%) &amp; Storage Dashboard</strong><br/>
      <img src="docs/assets/features/11-battery-storage-dashboard.png" alt="11 Battery and Storage Dashboard" width="100%"/>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>16 · Live Screenshot Auto-Push Toast</strong><br/>
      <img src="docs/assets/features/16-screenshot-auto-push.png" alt="16 Live Screenshot Auto-Push" width="100%"/>
    </td>
    <td width="50%">
      <strong>19 · Scheduled Nighttime Auto Photo Backup</strong><br/>
      <img src="docs/assets/features/19-scheduled-auto-backup.png" alt="19 Scheduled Nighttime Auto Photo Backup" width="100%"/>
    </td>
  </tr>
</table>

### 2. High-Speed Transfers, Proximity & Multi-Mac Pairing

<table>
  <tr>
    <td width="50%">
      <strong>02 · BLE Proximity "Chipkao-Transfer" (0.3m Radar)</strong><br/>
      <img src="docs/assets/features/02-ble-chipkao-transfer.png" alt="02 BLE Proximity Chipkao-Transfer" width="100%"/>
    </td>
    <td width="50%">
      <strong>03 · Parallel 6-Stream Chunked Transfer + SHA-256</strong><br/>
      <img src="docs/assets/features/03-parallel-chunked-transfer.png" alt="03 Parallel 6-Stream Chunked Transfer" width="100%"/>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>12 · Universal Clipboard Pinned Snippets &amp; File Copy-Paste</strong><br/>
      <img src="docs/assets/features/12-clipboard-pinned-files.png" alt="12 Universal Clipboard Pinned Snippets and Files" width="100%"/>
    </td>
    <td width="50%">
      <strong>17 · Multi-Mac Pairing &amp; Profile Switcher</strong><br/>
      <img src="docs/assets/features/17-multi-mac-pairing.png" alt="17 Multi-Mac Pairing and Profile Switcher" width="100%"/>
    </td>
  </tr>
</table>

### 3. Productivity, Notifications, Calls & Control

<table>
  <tr>
    <td width="50%">
      <strong>04 · Per-App Notification Filter</strong><br/>
      <img src="docs/assets/features/04-notification-filter.png" alt="04 Per-App Notification Filter" width="100%"/>
    </td>
    <td width="50%">
      <strong>05 · Mac Dialer &amp; Synced Call Log</strong><br/>
      <img src="docs/assets/features/05-mac-dialer-call-log.png" alt="05 Mac Dialer and Synced Call Log" width="100%"/>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>06 · Wireless Precision Trackpad &amp; macOS Shortcut Bar</strong><br/>
      <img src="docs/assets/features/06-wireless-trackpad-keyboard.png" alt="06 Wireless Trackpad and Keyboard" width="100%"/>
    </td>
    <td width="50%">
      <strong>07 · Android Material You Glance Home Widget</strong><br/>
      <img src="docs/assets/features/07-android-home-widget.png" alt="07 Android Material You Home Widget" width="100%"/>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>14 · Rich Notification Inline Actions (Reply / Read / Archive)</strong><br/>
      <img src="docs/assets/features/14-notification-actions.png" alt="14 Notification Inline Actions" width="100%"/>
    </td>
    <td width="50%">
      <strong>18 · Shared Real-Time Quick Notes / Scratchpad</strong><br/>
      <img src="docs/assets/features/18-shared-quick-notes.png" alt="18 Shared Real-Time Quick Notes" width="100%"/>
    </td>
  </tr>
</table>

### 4. Security, Focus Continuity & iOS Ecosystem

<table>
  <tr>
    <td width="50%">
      <strong>08 · Bidirectional macOS Focus ↔ Android DND Sync</strong><br/>
      <img src="docs/assets/features/08-dnd-focus-sync.png" alt="08 Bidirectional Focus and DND Sync" width="100%"/>
    </td>
    <td width="50%">
      <strong>13 · Find My Mac ("Ring My Mac" + Full-Screen Overlay)</strong><br/>
      <img src="docs/assets/features/13-find-my-mac.png" alt="13 Find My Mac" width="100%"/>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <strong>15 · BLE Auto-Lock &amp; Biometric-Gated Auto-Unlock</strong><br/>
      <img src="docs/assets/features/15-ble-auto-unlock.png" alt="15 BLE Auto-Lock and Biometric Auto-Unlock" width="100%"/>
    </td>
    <td width="50%">
      <strong>20 · Native SwiftUI iOS Companion App &amp; Share Extension</strong><br/>
      <img src="docs/assets/features/20-ios-companion-app.png" alt="20 Native SwiftUI iOS Companion App" width="100%"/>
    </td>
  </tr>
</table>

---

## System Architecture (Protocol v2 & mTLS 1.3)

```mermaid
flowchart LR
    subgraph Android["Android 12–15 (Kotlin + Jetpack Compose)"]
        A_UI["Bento Dashboard & Glance Widget"]
        A_SEC["AndroidKeyStore ECDSA P-256"]
        A_XFER["Room 6-Stream Transfer + WorkManager Backup"]
        A_AV["CameraX H.264 / 48kHz PCM / AudioTrack"]
        A_BLE["Zero-Location BLE Rotating Beacons"]
    end

    subgraph iOS["iOS 16+ (SwiftUI + Share Extension)"]
        I_UI["iPhone/iPad Dashboard & App Group Spool"]
        I_CORE["Shared DroidLinkCore SwiftPM"]
    end

    subgraph macOS["macOS 14+ Apple Silicon (SwiftUI + AppKit)"]
        M_CORE["Shared DroidLinkCore SwiftPM"]
        M_SRV["Network.framework mTLS 1.3 Host"]
        M_CAM["CoreMediaIO Virtual Camera (.systemextension)"]
        M_MIC["CoreAudio HAL Virtual Mic (DroidLinkAudio.driver)"]
        M_AUD["ScreenCaptureKit Reverse Audio"]
        M_WEB["Local Web Companion (:47980)"]
    end

    Android <-->|"mTLS 1.3 WSS :47921 / USB :47931\n(Protocol v2 JSON Envelopes)"| M_SRV
    Android <-->|"mTLS 1.3 6-Stream TCP :47922 / USB :47932\n(SHA-256 Resumable Chunks)"| M_SRV
    Android <-.->|"BLE 15m HMAC Beacons\n(Chipkao-Transfer & Auto-Lock/Unlock)"| M_CORE
    iOS <-->|"mTLS 1.3 :47921/:47922 + BLE"| M_SRV
    M_SRV -->|"Zero-Copy SharedFrameIPC"| M_CAM
    M_SRV -->|"Lock-Free POSIX Ring Buffer"| M_MIC
    M_AUD -->|"48kHz Low-Latency Stream"| M_SRV
    M_CORE --- M_SRV
    I_UI --- I_CORE
```

Read the full deep dive in **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** and our threat model in **[SECURITY.md](SECURITY.md)**.

---

## Build & Installation Guide

### 1. Android App (Gradle — Kotlin + Jetpack Compose)

Requires **JDK 17+** and Android SDK 35 (compileSdk 35 / minSdk 31):

```bash
# Run all JVM unit tests and build Debug + R8-hardened Release APKs
./gradlew :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease

# Output APKs:
# app/build/outputs/apk/debug/app-debug.apk
# app/build/outputs/apk/release/app-release.apk
```

*(Release signing uses environment variables / GitHub Actions Secrets: `DROIDLINK_KEYSTORE_PATH`, `DROIDLINK_KEYSTORE_PASSWORD`, `DROIDLINK_KEY_ALIAS`, `DROIDLINK_KEY_PASSWORD`. No keystore passwords are hardcoded in Gradle.)*

---

### 2. Shared Swift Package (`DroidLinkCore`)

Verify all shared protocol, security, pairing, proximity, and parallel transfer tests on macOS:

```bash
cd DroidLinkCore
swift test
```

---

### 3. macOS Host App + Camera Extension + CoreAudio HAL Virtual Mic

Requires **macOS 14+ (Apple Silicon)** and **Xcode 15.4+ / Swift 5.10+**:

```bash
cd macos

# 1. Run macOS unit tests
swift test

# 2. Build DroidLink.app, Finder Share Extension (.appex),
#    CoreMediaIO Camera System Extension (.systemextension),
#    and CoreAudio HAL Virtual Mic (DroidLinkAudio.driver)
./build.sh

# Optional: build into macos/build/DroidLink.app without installing to /Applications
INSTALL=0 ./build.sh
```

#### Activating Native Virtual Camera & Virtual Mic on macOS

1. **CoreMediaIO Virtual Camera (`com.droidlink.macos.camera-extension`):**
   - Launch `/Applications/DroidLink.app` (signed with a Developer ID / Apple Development team for system extensions via `SIGN_IDENTITY="Developer ID Application: ..."`).
   - Open **DroidLink → Virtual Camera → Activate Camera Extension**, then approve **DroidLink** under **System Settings → General → Login Items & Extensions → Camera Extensions**.
   - Select **"DroidLink Virtual Camera"** in Zoom, Google Meet, Microsoft Teams, OBS, or Photo Booth.
2. **CoreAudio HAL Virtual Mic (`DroidLinkAudio.driver` — No BlackHole Needed):**
   - Install the bundled HAL plugin from `DroidLink.app/Contents/Library/Audio/DroidLinkAudio.driver` (either via **DroidLink → Settings → Install Virtual Mic Driver** or manually):
     ```bash
     sudo cp -R /Applications/DroidLink.app/Contents/Library/Audio/DroidLinkAudio.driver /Library/Audio/Plug-Ins/HAL/
     sudo killall coreaudiod
     ```
   - Select **"DroidLink Virtual Mic"** under **System Settings → Sound → Input**.

---

### 4. iOS & iPadOS Companion App (`XcodeGen` + Xcode)

Requires **Xcode 15.4+** and **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`):

```bash
cd ios
xcodegen generate
open DroidLinkiOS.xcodeproj
```

1. In Xcode, select your Apple Development Team for both **`DroidLinkiOS`** (`com.droidlink.ios`) and **`DroidLinkiOSShareExtension`** (`com.droidlink.ios.share-extension`) and ensure the shared App Group matches your team prefix.
2. Run on iPhone or iPad (iOS 16+) — `DroidLinkCore` is linked automatically via `../DroidLinkCore`.
3. Pair with one or more Macs using `dl2://` QR scan or Bonjour 6-digit SAS verification.

---

### 5. Optional USB-C High-Speed Tunnel (`adb forward`)

1. Enable **USB Debugging** on Android (**Settings → Developer options**).
2. Connect via USB-C and approve the Mac RSA prompt.
3. DroidLink automatically tunnels `127.0.0.1:47931` (Control WSS) and `127.0.0.1:47932` (6-Stream Data TCP) and fails over seamlessly to Wi-Fi when unplugged.

---

## Permissions & Troubleshooting

See **[docs/PERMISSIONS.md](docs/PERMISSIONS.md)** for the full platform-by-platform permission and graceful fallback reference.

| Symptom / Area | Platform | Likely Cause | Fix |
|---|---|---|---|
| **Devices don't discover each other on Wi-Fi** | All | Guest Wi-Fi client isolation or VPN blocking LAN | Connect to the same non-isolated Wi-Fi SSID, allow DroidLink in macOS Firewall, or plug in USB-C |
| **Android 13+ greys out Notification Access** | Android | Android sideloaded Restricted Settings guard | **Settings → Apps → DroidLink → ⋮ → Allow restricted settings**, then enable Notification Access |
| **Virtual Camera missing in Zoom / Meet** | macOS | Camera System Extension not approved or ad-hoc signed | Build with a signed Apple Team (`SIGN_IDENTITY`), approve in **Login Items & Extensions → Camera Extensions**, and relaunch the video call app |
| **Virtual Mic missing in Sound Input** | macOS | `DroidLinkAudio.driver` not copied or `coreaudiod` not reloaded | Copy `DroidLinkAudio.driver` to `/Library/Audio/Plug-Ins/HAL/` and run `sudo killall coreaudiod` |
| **Wireless Trackpad moves don't register** | macOS | Accessibility permission not granted | Enable `DroidLink.app` in **System Settings → Privacy & Security → Accessibility** |
| **Reverse Audio silent on phone** | macOS | Screen & System Audio Recording denied | Grant **System Audio Recording** to `DroidLink.app` under **Privacy & Security** |
| **BLE Chipkao-Transfer / Auto-Lock inactive** | Android / macOS / iOS | Bluetooth off or Nearby Devices denied | Grant `BLUETOOTH_SCAN`/`ADVERTISE` (Android 12+, zero location) and macOS/iOS Bluetooth access |
| **Certificate mismatch after app reinstall** | All | Old pinned X.509 fingerprint still stored | Use **Reset & Re-Pair** in Settings or scan a fresh `dl2://` QR code to atomically update the host pin |

---

## Documentation & Security

- **[CHANGELOG.md](CHANGELOG.md)** — Full `v3.1.0`, `v3.0.0` & `v2.5.0` release notes (`Added`, `Changed`, `Security`)
- **[docs/RELEASE_CHECKLIST_v3.1.0.md](docs/RELEASE_CHECKLIST_v3.1.0.md)** — Real-device M4 Mac / Mac mini + Android `v3.1.0` verification checklist
- **[INSTALL.md](INSTALL.md)** — Zero-Developer-Options setup guide for Android, macOS, and iOS
- **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** — Protocol v2/v3, mTLS 1.3 pinning, 4-Mode Multi-Network, Zero-ADB Mirroring, CMIO Camera + CoreAudio HAL IPC, `DroidLinkCore`
- **[docs/PERMISSIONS.md](docs/PERMISSIONS.md)** — Complete Android, macOS & iOS permissions table and graceful fallback behavior
- **[SECURITY.md](SECURITY.md)** — Threat model, mTLS 1.3 media encryption, R8 hardening, biometric Auto-Unlock boundaries & vulnerability reporting
- **[CONTRIBUTING.md](CONTRIBUTING.md)** — Contribution workflow & coding standards

---

## License, Attribution & Commercial Royalty Terms

**DroidLink v3.1.0** is created and maintained by **Vaibhav Tripathi** and released under the **[DroidLink Source-Available Dual License (v1.0)](LICENSE)**:

- **Free Personal, Educational & Non-Commercial Use:**
  You may freely view, fork, build, modify, and use DroidLink for personal, educational, academic research, and non-commercial purposes — provided you retain copyright notices and display `"Built with DroidLink by Vaibhav Tripathi"` in source files and UI credits.
- **Commercial Use & Royalty Licensing:**
  Any commercial distribution, paid/freemium app store release, SaaS/enterprise deployment, or OEM integration requires a separate Commercial License Agreement with **Vaibhav Tripathi**, including an agreed revenue-share/royalty and mandatory visible attribution (`"Powered by DroidLink — Created by Vaibhav Tripathi"`) in the derivative app's About/Credits screen and store listing. See [COMMERCIAL_LICENSE.md](COMMERCIAL_LICENSE.md) for details.
- **Third-Party Notices:** Standalone third-party open-source tools and adapted components retain their respective licenses in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
