<div align="center">

# DroidLink `v3.1.0`

**Your Android. Your iPhone. Your Mac.**
*One Zero-Cloud, Zero-Developer-Options Continuity Ecosystem.*

[![Version](https://img.shields.io/badge/Release-v3.1.0-38BDF8?style=for-the-badge)](https://github.com/akarsh-tiwari/DroidLink/releases)
[![Platforms](https://img.shields.io/badge/Platforms-Android_12--15_%E2%80%A2_macOS_14%2B_%E2%80%A2_iOS_16%2B-0B0F17?style=for-the-badge)](#-cross-platform-feature-matrix)
[![Security](https://img.shields.io/badge/Security-mTLS_1.3_%2B_ECDSA_P--256-10B981?style=for-the-badge)](#-system-architecture)
[![Zero-Dev](https://img.shields.io/badge/Developer_Options-Not_Required-059669?style=for-the-badge)](#-zero-adb-screen-mirroring--remote-input)
[![License](https://img.shields.io/badge/License-Non--Commercial_Source--Available-F59E0B?style=for-the-badge)](#-license--non-commercial-terms)

---

**DroidLink** is a native **Android + macOS + iOS** continuity suite created by **Vaibhav Tripathi**.
Built with **zero cloud servers, zero user accounts, zero telemetry, zero required Android Developer Options**, and **mandatory Mutual-TLS 1.3** across every control, transfer, webcam, audio, and remote desktop channel.

[What's New in v3.1.0](#-whats-new-in-v310) · [Every Feature Explained](#-complete-feature-guide) · [Feature Matrix](#-cross-platform-feature-matrix) · [Visual Previews](#-visual-feature-showcase) · [Install & Build](#-build--installation-guide) · [License](#-license--non-commercial-terms)

</div>

---

## ✨ What's New in `v3.1.0`

- **🖥️ Mac Remote Desktop & Headless Mac mini Mode (`FEAT-23`):** Fullscreen Android client to view and operate your Mac (or a headless Mac mini) over mTLS 1.3 with Trackpad & Direct Touch modes, dynamic virtual display resolution presets, **Privacy Curtain** screen blackout, and optional Mac audio streaming.
- **🔄 In-App GitHub Release Notifier & Verified Updater (`FEAT-24`):** Zero-telemetry release checker for macOS & Android with `SHA256SUMS.txt` cryptographic verification, current-version-only What's New notes, in-place Android APK update flow, and automatic pause in **LAN-Only Strict Mode**.
- **🌐 Direct Tailscale & WireGuard Mesh VPN (`FEAT-11`):** Automatic peer ranking across USB Direct, Local LAN, Tailscale, and WireGuard (`tun`/`utun`) while rejecting cloud relay/TURN markers.
- **📱 Sidecar Extended Display & Universal Control (`FEAT-4` / `FEAT-5`):** Turn your Android tablet/phone into a hardware-accelerated HEVC extended Mac display with stylus pressure, or glide seamlessly across edges with shared cursor & keyboard.
- **🔐 Biometric Mac `sudo` / SSH Approvals (`FEAT-8`):** Approve Mac terminal `sudo` and SSH prompts from your phone using `BiometricPrompt` + 30-second single-use ECDSA P-256 challenges over mTLS 1.3.
- **🛡️ Privacy Shield, Smart Eco Power & Guest Drop (`FEAT-12` / `FEAT-18`):** Sensitive-app blackout exclusions, tamper-evident local audit logs, event-driven battery efficiency, `dl2://` QR pairing, and a browser **Guest Drop (`/guest`)** portal on `:47980`.

---

## 🚀 Complete Feature Guide

### 1. Remote Desktop, Sidecar & Universal Control
- **Mac Remote Desktop & Headless Mac mini Mode (`FEAT-23`):** Control your Mac from anywhere on LAN, USB, or Tailscale/WireGuard. Switch between **Precision Trackpad** and **Direct Touch** modes, change virtual display resolutions on the fly, stream Mac system audio, and enable **Privacy Curtain** so your physical Mac monitor stays black while you work remotely.
- **Sidecar Extended Display (`FEAT-4`):** Use your Android phone or tablet as a wireless second macOS monitor powered by hardware HEVC decoding with **stylus pressure & tilt** support.
- **Universal Control Edge (`FEAT-5`):** Move your Mac's mouse cursor and keyboard focus smoothly across the screen edge onto your paired Android device.

### 2. Zero-ADB Screen Mirroring & Remote Control
- **60 / 120 FPS Zero-Developer-Options Mirroring (`:47925` mTLS):** Mirror your Android screen to macOS using `MediaProjection` + hardware H.264 (`MediaCodec`) and Metal `AVSampleBufferDisplayLayer` — **no USB Debugging or Developer Options required**.
- **Internal Audio + Live Controls:** Streams Android 10+ internal app audio alongside video, with live `60Hz / 120Hz`, `Fit / Fill / 1:1`, `Rotate 90°`, and `Mute` controls.
- **Remote Input & Finder Drag-and-Drop:** Click, drag, scroll, type, and navigate (`Back`, `Home`, `Recents`, `Lock`) from Mac via `AccessibilityService`, and drag files straight from **macOS Finder** onto the mirrored Android window.
- **Optional `scrcpy` Power Mode:** Legacy `adb` / `scrcpy` remains available for power users who want it.

### 3. Pro Virtual Camera & Audio Studio
- **1080p60 CoreMediaIO Virtual Webcam (`:47924` mTLS):** Turns your Android or iPhone camera into a native `"DroidLink Virtual Camera"` inside **Zoom, Google Meet, Microsoft Teams, OBS, and Photo Booth**, complete with `1080p60`, digital zoom (`1.0x–8.0x`), tap-to-focus metering, exposure compensation, orientation lock, and LED torch controls.
- **Zero-Driver CoreAudio HAL Virtual Microphone:** Built-in C11 `DroidLinkAudio.driver` exposes `"DroidLink Virtual Mic"` (48 kHz PCM) in macOS Sound Input using a lock-free ring buffer and unity-gain `tanh` soft-limiter DSP — **no BlackHole or third-party virtual cable needed**.
- **Reverse Audio Streaming (Mac → Android / iOS):** Capture Mac system audio via `ScreenCaptureKit` and stream it low-latency (`0xD2` UDP) to your Android phone or iPhone/iPad.

### 4. High-Speed File Transfers, Folder Sync & Guest Drop
- **Parallel 6-Stream SHA-256 Chunked Transfer (`:47922` / `:47932` mTLS):** Splits large files across up to 6 concurrent mTLS TCP streams with per-chunk + final `SHA-256` verification, persistent Room/SQLite chunk bitmaps, Pause/Resume across disconnects, and live speed/ETA telemetry.
- **Smart Two-Way Folder Sync:** Synchronizes folders between Android and Mac using `SHA-256` delta-deduplication and configurable conflict resolution (`KEEP_NEWEST`, `KEEP_BOTH_RENAMED`, `PREFER_ANDROID`, `PREFER_MAC`).
- **Universal Clipboard + Pinned Snippets + File Copy-Paste:** Bidirectional text, rich snippet pinning, and file clipboard sync across Android, macOS, and iOS.
- **Live Screenshot Auto-Push & Nighttime Photo Backup:** Instantly beams new Android screenshots to your Mac with a floating toast (`Open • Copy • Dismiss`), plus scheduled `WorkManager` nighttime photo backups.
- **Hardened Local Web Companion & Guest Drop (`:47980`):** Share files with any browser on your local network via one-time PIN / QR-authenticated endpoints and a clean **`/guest`** drag-and-drop upload page.

### 5. Continuity v3, Proximity & Daily Productivity
- **Cross-Device Handoff:** Continue open browser URLs or text drafts seamlessly across Android, macOS, and iOS (5-minute TTL).
- **Allowlisted Mac Quick Actions & Macro Deck:** Trigger **Lock Mac**, **Sleep Display**, **Keep Awake (IOKit Caffeine)**, **Mac Screenshot → Phone**, **Mute Audio**, **Dark Mode**, **Open Link**, and custom Macro Deck shortcuts — strictly allowlisted with zero arbitrary shell execution.
- **Smart 2FA OTP Auto-Bridge:** Extracts incoming SMS/notification verification codes locally on Android, streams them over mTLS with a 90-second TTL, and copies them to macOS pasteboard as `TransientType` / `ConcealedType` (hidden from clipboard history managers).
- **Shared Focus / Pomodoro Timer & Bidirectional DND Sync:** Synchronized focus countdown across devices with bidirectional **macOS Focus ↔ Android Do Not Disturb** mirroring.
- **BLE Proximity `"Chipkao-Transfer"` & Biometric Auto-Lock/Unlock:** Zero-location rotating 15-minute HMAC BLE beacons power 0.3m tap-to-send proximity transfers, walk-away Mac Auto-Lock, and `BiometricPrompt`-gated Auto-Unlock.
- **Wireless Precision Trackpad & macOS Shortcut Bar:** Multi-touch trackpad on Android & iOS (1-finger move/tap, 2-finger scroll/right-click, pinch-to-zoom, 3-finger Mission Control) with quick `Cmd+C`, `Cmd+V`, `Cmd+Tab`, `Esc`, and Spotlight keys.
- **Shared Quick Notes, Document Scanner & Live Text OCR:** Real-time synced scratchpad plus on-device ML Kit / Vision document scanning and OCR text extraction.

### 6. Notifications, Calls, Widgets & Quick Tiles
- **Per-App Notification Filter & Rich Inline Actions:** Choose exactly which Android apps sync to macOS `UNUserNotificationCenter`, and **Reply**, **Mark as Read**, **Archive**, or **Dismiss** directly from your Mac. Includes an Android 13–15 **Restricted Settings Helper** for sideloaded APKs.
- **Mac Dialer & Synced Call Log:** View Incoming / Outgoing / Missed call history and place, answer, or decline phone calls from your Mac.
- **Android Material You Glance Widget & Quick Settings Tiles:** Home-screen Glance widget (`Send File`, `Push Clipboard`, `Ring Mac`, live battery/connection telemetry) plus Android Quick Settings tiles for **Push Clipboard**, **Screen Mirror**, and **Quick Send File**.
- **Find My Mac & Find My Phone:** Ring your Mac with a full-screen visual alert or locate your Android phone at max volume from the macOS menu bar or `⌘K` Command Palette.

### 7. Security, Multi-Network & Reliability
- **Mandatory mTLS 1.3 & Hardware-Backed ECDSA P-256 Pinning:** Every control, transfer, webcam, mirror, and remote desktop socket requires Mutual-TLS 1.3 with `AndroidKeyStore` / macOS Keychain pinned certificates and `dl2://` QR + 6-digit SAS verification.
- **4-Mode Zero-Dev Multi-Network Engine:** Automatically ranks and fails over across **USB Tethering (RNDIS/ECM)**, **Wi-Fi LAN / Routerless `LocalOnlyHotspot` & QR**, **Tailscale / WireGuard Mesh VPN**, and **RFC 5389 STUN/ICE**, with strict 10-second timeouts and optional **LAN-Only Strict Mode**.
- **Privacy Shield, Offline Queue & 1-Click Diagnostics:** Blackout protection for sensitive apps, tamper-evident local audit logs, offline action queuing, and redacted diagnostic bundle export.

---

## 📊 Cross-Platform Feature Matrix

| # | Feature | Android (12–15) | macOS (14+ Apple Silicon) | iOS (16+ iPhone / iPad) |
|---:|---|:---:|:---:|:---:|
| 1 | **Mac Remote Desktop & Headless Mac mini (`FEAT-23`)** | ✅ Client | ✅ Host | — |
| 2 | **Sidecar Extended Display & Stylus Pressure (`FEAT-4`)** | ✅ Display | ✅ Virtual Display | — |
| 3 | **Universal Control Edge (`FEAT-5`)** | ✅ Receiver | ✅ Edge Host | — |
| 4 | **Biometric Mac `sudo` / SSH Approvals (`FEAT-8`)** | ✅ `BiometricPrompt` | ✅ Socket Server | — |
| 5 | **Zero-ADB 60/120 FPS Mirroring & Remote Input** | ✅ `MediaProjection` | ✅ Metal Receiver | — |
| 6 | **1080p60 Pro Virtual Webcam (`:47924` mTLS)** | ✅ CameraX H.264 | ✅ CMIO Extension | ✅ AVFoundation |
| 7 | **CoreAudio HAL Virtual Mic (`tanh` DSP)** | ✅ 48 kHz PCM | ✅ `DroidLinkAudio.driver` | ✅ 48 kHz PCM |
| 8 | **Reverse Audio Streaming (Mac → Phone / iOS)** | ✅ `AudioTrack` | ✅ `ScreenCaptureKit` | ✅ `AVAudioEngine` |
| 9 | **Parallel 6-Stream SHA-256 Transfer & Folder Sync** | ✅ Room Bitmap | ✅ SQLite3 + Finder | ✅ Share Ext |
| 10 | **4-Mode Multi-Network + Tailscale/WireGuard VPN** | ✅ Auto Ranker | ✅ Auto Ranker | ✅ Wi-Fi / VPN |
| 11 | **Continuity v3 (Handoff, Actions, 2FA OTP, Focus)** | ✅ Full Suite | ✅ Menu Bar + `⌘K` | ✅ Full Suite |
| 12 | **BLE `"Chipkao-Transfer"` & Biometric Auto-Unlock** | ✅ Zero-Location BLE | ✅ CoreBluetooth | ✅ CoreBluetooth |
| 13 | **Universal Clipboard, Pinned Snippets & Quick Notes** | ✅ Room + Glance | ✅ Transient Pasteboard | ✅ Synced |
| 14 | **Per-App Notification Filter & Rich Inline Actions** | ✅ `RemoteInput` | ✅ Reply/Read/Archive | — *(iOS sandbox)* |
| 15 | **Mac Dialer & Synced Call Log** | ✅ Telephony | ✅ Native Dialpad | — |
| 16 | **Wireless Trackpad, Macro Deck & Shortcut Bar** | ✅ Multi-Touch | ✅ `CGEvent` | ✅ Multi-Touch |
| 17 | **Material You Glance Widget & Quick Settings Tiles** | ✅ Glance + Tiles | ✅ Menu Bar Popover | — |
| 18 | **Screenshot Auto-Push & Nighttime Photo Backup** | ✅ WorkManager | ✅ Instant Toast | ✅ Photo Backup |
| 19 | **Document Scanner, Live Text OCR & Find My Mac/Phone** | ✅ ML Kit | ✅ Ring / Vision | ✅ Quick Drop |
| 20 | **Local Web Companion & Guest Drop (`/guest`)** | — | ✅ `:47980` PIN/QR | — |
| 21 | **In-App GitHub Release Updater (`FEAT-24`)** | ✅ SHA-256 + APK | ✅ SHA-256 + Relaunch | — |
| 22 | **Privacy Shield, Smart Eco Power & LAN Strict Mode** | ✅ Full | ✅ Full | ✅ Core |

---

## 🖼️ Visual Feature Showcase

> All 20 showcase previews are rendered from the unified DroidLink Obsidian-Slate design system (`scripts/generate_showcase_assets.py`).

### Core Hardware & Media Continuity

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

### High-Speed Transfers, Proximity & Multi-Mac Pairing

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

### Productivity, Notifications, Calls & Control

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

### Security, Focus Continuity & iOS Ecosystem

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

## 🏗️ System Architecture

```mermaid
flowchart LR
    subgraph Android["Android 12–15 (Kotlin + Jetpack Compose)"]
        A_UI["Bento Dashboard, Tiles & Glance Widget"]
        A_SEC["AndroidKeyStore ECDSA P-256 + BiometricPrompt"]
        A_XFER["Room 6-Stream Transfer + WorkManager Backup"]
        A_AV["CameraX H.264 / MediaProjection / Remote Desktop"]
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
        M_AUD["ScreenCaptureKit Reverse Audio & Remote Desktop"]
        M_WEB["Local Web Companion + Guest Drop (:47980)"]
    end

    Android <-->|"mTLS 1.3 WSS :47921 / USB :47931\n(Protocol v2/v3 JSON Envelopes)"| M_SRV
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

## 🛠️ Build & Installation Guide

### 1. Prebuilt Releases (Recommended)
Download the latest signed Android `.apk`, macOS `.zip` (`DroidLink.app`), and `SHA256SUMS.txt` directly from **[GitHub Releases](https://github.com/akarsh-tiwari/DroidLink/releases)**.

### 2. Android App (Gradle — Kotlin + Jetpack Compose)

Requires **JDK 21** (or 17+) and Android SDK 35 (`compileSdk 35` / `minSdk 31`):

```bash
cd android
./gradlew :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease
```

### 3. Shared Swift Package (`DroidLinkCore`)

```bash
cd DroidLinkCore
swift test
```

### 4. macOS Host App + Extensions (`macOS 14+ Apple Silicon`)

```bash
cd macos
swift test
./build.sh
# Optional without installing to /Applications:
INSTALL=0 ./build.sh
```

<details>
<summary>Activating Native Virtual Camera & Virtual Mic on macOS</summary>

1. **CoreMediaIO Virtual Camera (`com.droidlink.macos.camera-extension`):**
   - Launch `/Applications/DroidLink.app` (signed with `SIGN_IDENTITY="Developer ID Application: ..."` for system extensions).
   - Open **DroidLink → Virtual Camera → Activate Camera Extension**, then approve under **System Settings → General → Login Items & Extensions → Camera Extensions**.
2. **CoreAudio HAL Virtual Mic (`DroidLinkAudio.driver` — No BlackHole Needed):**
   ```bash
   sudo cp -R /Applications/DroidLink.app/Contents/Library/Audio/DroidLinkAudio.driver /Library/Audio/Plug-Ins/HAL/
   sudo killall coreaudiod
   ```
   Select **"DroidLink Virtual Mic"** under **System Settings → Sound → Input**.

</details>

### 5. iOS & iPadOS Companion App (`XcodeGen` + Xcode)

```bash
cd ios
xcodegen generate
open DroidLinkiOS.xcodeproj
```

---

## 🔐 Permissions & Troubleshooting

See **[docs/PERMISSIONS.md](docs/PERMISSIONS.md)** for the full platform-by-platform permission and graceful fallback reference.

| Symptom / Area | Platform | Likely Cause | Fix |
|---|---|---|---|
| **Devices don't discover each other on Wi-Fi** | All | Guest Wi-Fi client isolation or VPN blocking LAN | Connect to the same non-isolated Wi-Fi SSID, allow DroidLink in macOS Firewall, use Tailscale/WireGuard, or plug in USB-C |
| **Android 13+ greys out Notification Access** | Android | Sideloaded Restricted Settings guard | **Settings → Apps → DroidLink → ⋮ → Allow restricted settings**, then enable Notification Access |
| **Virtual Camera missing in Zoom / Meet** | macOS | Camera System Extension not approved or ad-hoc signed | Build with a signed Apple Team (`SIGN_IDENTITY`), approve in **Login Items & Extensions → Camera Extensions**, and relaunch the video call app |
| **Virtual Mic missing in Sound Input** | macOS | `DroidLinkAudio.driver` not copied or `coreaudiod` not reloaded | Copy `DroidLinkAudio.driver` to `/Library/Audio/Plug-Ins/HAL/` and run `sudo killall coreaudiod` |
| **Wireless Trackpad moves don't register** | macOS | Accessibility permission not granted | Enable `DroidLink.app` in **System Settings → Privacy & Security → Accessibility** |
| **Reverse Audio / Remote Desktop silent** | macOS | Screen & System Audio Recording denied | Grant **Screen & System Audio Recording** to `DroidLink.app` under **Privacy & Security** |
| **BLE Chipkao-Transfer / Auto-Lock inactive** | Android / macOS / iOS | Bluetooth off or Nearby Devices denied | Grant `BLUETOOTH_SCAN`/`ADVERTISE` (Android 12+, zero location) and macOS/iOS Bluetooth access |
| **Certificate mismatch after app reinstall** | All | Old pinned X.509 fingerprint still stored | Use **Reset & Re-Pair** in Settings or scan a fresh `dl2://` QR code to atomically update the host pin |

---

## 📚 Documentation & Security

- **[CHANGELOG.md](CHANGELOG.md)** — Full `v3.1.0`, `v3.0.0` & `v2.5.0` release notes
- **[docs/RELEASE_CHECKLIST_v3.1.0.md](docs/RELEASE_CHECKLIST_v3.1.0.md)** — Real-device M4 Mac / Mac mini + Android `v3.1.0` verification checklist
- **[INSTALL.md](INSTALL.md)** — Zero-Developer-Options setup guide for Android, macOS, and iOS
- **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)** — Protocol v2/v3, mTLS 1.3 pinning, 4-Mode Multi-Network, Zero-ADB Mirroring, CMIO Camera + CoreAudio HAL IPC
- **[docs/PERMISSIONS.md](docs/PERMISSIONS.md)** — Complete Android, macOS & iOS permissions table and graceful fallback behavior
- **[SECURITY.md](SECURITY.md)** — Threat model, mTLS 1.3 media encryption, R8 hardening, biometric Auto-Unlock boundaries
- **[CONTRIBUTING.md](CONTRIBUTING.md)** — Contribution workflow & coding standards

---

## ⚖️ License & Non-Commercial Terms

**DroidLink `v3.1.0`** is created and maintained by **Vaibhav Tripathi** (`Copyright (c) 2026 Vaibhav Tripathi`) and licensed under the **[DroidLink Source-Available Dual License (v1.0)](LICENSE)**:

- ✅ **Free Personal, Educational & Non-Commercial Use & Modification:**
  Anyone may freely **view, download, fork, compile, modify, and use** DroidLink for **personal, educational, academic research, and non-commercial purposes**, provided you keep all copyright notices intact and preserve visible author credit (`"Built with DroidLink by Vaibhav Tripathi"`).
- 🚫 **No Commercial Use Without a Commercial License:**
  **Commercial use is strictly prohibited** under the free tier. You may **not** sell, monetize, sublicense, bundle into paid products/services, offer as SaaS/freemium/ad-supported apps, or deploy DroidLink for commercial/corporate operations without a separate signed **Commercial License Agreement** with **Vaibhav Tripathi** (see [COMMERCIAL_LICENSE.md](COMMERCIAL_LICENSE.md)).
- 📦 **Third-Party Components:** Standalone third-party open-source dependencies retain their respective licenses in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
