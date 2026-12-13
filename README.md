# DroidLink `v2.5.0`

> **Your Android. Your Mac. One Ecosystem.**

![Version](https://img.shields.io/badge/version-2.5.0-2563EB?style=for-the-badge)
![License](https://img.shields.io/badge/license-Source--Available_Dual_v1.0-10B981?style=for-the-badge)
![macOS](https://img.shields.io/badge/macOS-14%2B_Apple_Silicon-1E293B?style=for-the-badge&logo=apple)
![Android](https://img.shields.io/badge/Android-12%2B_(API_31%E2%80%9335)-0F172A?style=for-the-badge&logo=android)
![Security](https://img.shields.io/badge/Security-Mutual--TLS_1.3_%7C_Zero_Cloud-059669?style=for-the-badge)

![DroidLink v2.5.0 Continuity Overview](docs/images/01-hero-banner.png)

**DroidLink** is a native **macOS + Android Continuity Ecosystem** engineered for Apple Silicon Macs (macOS 14+) and Android smartphones (Android 12+ / API 31–35). Created by **Vaibhav Tripathi**, DroidLink delivers AirDrop-grade file and folder transfers, Universal Clipboard history, live notification mirroring, inline SMS threads, incoming call control, Keynote/media remote, hardware H.264 Virtual Camera & Mic streaming, Find My Phone, and a browser-based Web Companion — **with zero cloud servers, zero accounts, zero telemetry, and end-to-end Mutual-TLS 1.3 security**.

---

## Table of Contents

1. [What's New in v2.5.0](#whats-new-in-v250)
2. [Zero-Cloud Mutual-TLS 1.3 Architecture](#zero-cloud-mutual-tls-13-architecture)
3. [Feature-by-Feature Breakdown (Android & macOS)](#feature-by-feature-breakdown-android--macos)
4. [Installation & Setup Guide](#installation--setup-guide)
5. [Keyboard Shortcuts & Ports Reference](#keyboard-shortcuts--ports-reference)
6. [Troubleshooting](#troubleshooting)
7. [Contributing & Community](#contributing--community)
8. [License, Attribution & Commercial Royalty Terms](#license-attribution--commercial-royalty-terms)

---

## What's New in v2.5.0

- **In-App Onboarding & License Credits:** Native **"What's New in DroidLink v2.5.0"** sheet on Android & macOS (`last_seen_version == "2.5.0"`), reopenable anytime from **Settings → What's New**, plus a dedicated **License & Credits** section.
- **Protocol v2 (`protocol/protocol-spec-v2.json`):** Typed JSON control envelopes (`ProtocolV2.swift` / `ProtocolV2.kt`) across 9 synchronized continuity modules.
- **Fast CameraX + ML Kit QR Pairing (`dl2://`):** Sub-second center-crop barcode scanning with haptic feedback and atomic SHA-256 certificate pin updates on re-pair.
- **Dual-Engine Auto-Reconnect:** Seamless USB ADB (`127.0.0.1:47931/47932`) + Wi-Fi 5GHz (`47921/47922`) failover with `2s → 4s → 8s` backoff and instant network/Bonjour triggers.
- **Web Companion (`:47980`):** Zero-install local browser portal on macOS for iPhone, iPad, Windows, or Linux file & clipboard sharing.
- **Virtual A/V Bridge, Slide Remote & Find My Phone:** Stream 1080p hardware H.264 video + 48 kHz PCM audio, drive Keynote/PowerPoint presentations, and ring silent Android phones with full-screen lockscreen alert + LED torch strobe.

---

## Zero-Cloud Mutual-TLS 1.3 Architecture

![Mutual-TLS 1.3 Architecture](docs/images/02-architecture-tls.png)

Every byte exchanged between Mac and Android stays inside your local Wi-Fi LAN or USB cable:

1. **Hardware-Backed ECDSA P-256 Identity:**
   - **Android:** Generates an ECDSA P-256 keypair inside `AndroidKeyStore` (`IdentityStore.kt`) and exports its self-signed X.509 certificate + SHA-256 fingerprint.
   - **macOS:** Stores the local identity and pinned Android certificates in the macOS Keychain (`DroidLinkKeychain.swift` + `DeviceTrustStore.swift`).
2. **Strict Mutual-TLS 1.3 Certificate Pinning:**
   - Both endpoints enforce client and server X.509 certificates (`needClientAuth = true`) on Control Plane WebSockets (`47921` / `47931`) and Data Plane TCP streams (`47922` / `47932`).
   - Unknown or mismatched SHA-256 certificate fingerprints are rejected immediately before any payload is processed.
3. **Ephemeral Forward-Secret Payload Sealing & Path Guards:**
   - Sensitive clipboard updates are sealed via `SessionCipher` (AES-GCM), and all incoming file offers validate relative paths against traversal (`..`, symlinks, null bytes) and verify `SHA-256` digests before committing to disk.

---

## Feature-by-Feature Breakdown (Android & macOS)

### 1. macOS Translucent Menu Bar & Continuity Dashboard

![macOS Menu Bar & Continuity Dashboard](docs/images/03-macos-menubar.png)

- **macOS (`MenuBarPopoverView.swift`, `DashboardWindow.swift`, `DroidLinkApp.swift`):** Built with SwiftUI and `NSVisualEffectView` (`.ultraThinMaterial`). Features a multi-device switcher, live circular battery ring, USB/Wi-Fi latency pill, drag-and-drop AirDrop target, and 1-click tiles for Screen Mirroring, Files, Clipboard, Virtual Cam, Slide Remote, and Find My Phone.
- **Native Finder Integration:** Drag files onto `DroidLink.app`, use **Finder → Quick Actions / Services → Send to Android with DroidLink**, or drag Android files straight out of the dashboard via file promises.

---

### 2. Android Material 3 Dashboard & Quick Actions

![Android Material 3 Dashboard](docs/images/04-android-dashboard.png)

- **Android (`DashboardScreen.kt`, `Theme.kt`, `WhatsNewSheet.kt`):** Adaptive Material 3 & Pure Obsidian AMOLED UI with live mTLS tunnel telemetry, one-tap **Send Files / Folders**, **Send Clipboard**, **Latest Screenshot**, **Slide & Media Remote**, **Permission Health**, and **What's New in v2.5.0**.
- **Zero-Open Share Sheet & Quick Tile:** Share directly from Gallery/Files (`InstantShareActivity`) or push selected text (`ClipboardSyncActivity`) and Quick Settings Tile (`MacConnectTileService` / `DroidLinkClipboardTileService`).

---

### 3. Fast CameraX QR Pairing & Dual-Engine Auto-Reconnect

![Fast CameraX QR & Dual-Engine Reconnect](docs/images/05-qr-dual-reconnect.png)

- **Android (`FastQRScannerModule.kt`, `AutoReconnectEngine.kt`, `PeerSessionManager.kt`):** CameraX `720p` analysis paired with ML Kit Barcode Scanning reads compact `dl2://` QR URIs in milliseconds. `AutoReconnectEngine` listens on `NsdManager` (`_droidlink._tcp.`) + UDP subnet beacon (`47923`) + `ConnectivityManager` callbacks.
- **macOS (`QRPairingModule.swift`, `AutoReconnectEngine.swift`, `DeviceTrustStore.swift`):** Generates crisp `dl2://` QR cards and automatically prioritizes `adb forward` (`127.0.0.1:47931/47932`) over Wi-Fi, failing over seamlessly with `2s → 4s → 8s` backoff and atomic pin replacement when a device is reinstalled.

---

### 4. High-Speed TCP File, Folder Sync & Auto Photo Backup

![File & Folder Sync](docs/images/06-file-folder-sync.png)

- **Android (`FileAndFolderSyncModule.kt`, `TransferCoordinator.kt`):** Streams files and recursive SAF directory trees in 128 KB chunks over mTLS TCP (`47922`/`47932`) with live `MB/s` + ETA notifications and a `MediaStore` observer for automatic Wi-Fi Photo Backup.
- **macOS (`FileAndFolderSyncModule.swift`, `DroidLinkTransferEngine.swift`):** Verifies SHA-256 checksums, writes collision-safe filenames to `~/Downloads/DroidLink` and `~/Pictures/DroidLink Backup`, and performs delta folder manifest diffing.

---

### 5. Universal Clipboard History

![Universal Clipboard](docs/images/07-universal-clipboard.png)

- **macOS (`ClipboardHistoryModule.swift`, `ClipboardSyncManager.swift`):** Monitors `NSPasteboard` changes, maintains a 25-item searchable history, and respects `org.nspasteboard.ConcealedType` so password-manager secrets never leave your Mac.
- **Android (`ClipboardHistoryModule.kt`, `ClipboardBridge.kt`):** Writes incoming clipboard updates silently in the background, syncs outbound on focus/resume, Quick Settings Tile, or `ACTION_PROCESS_TEXT`, and skips `EXTRA_IS_SENSITIVE` OTP/password clips.

---

### 6. Live Notification Mirroring, SMS Threads & Call Alerts

![Notifications, SMS & Calls](docs/images/08-notifications-calls.png)

- **Android (`NotificationSyncModule.kt`, `SmsAndCallModule.kt`, `MacConnectNotificationListener.kt`):** Captures active notifications and executes `RemoteInput` `PendingIntent` inline replies directly from Mac; reads/sends SMS via `SmsManager` + `ContactsContract` and monitors calls via `TelephonyCallback` + `TelecomManager`.
- **macOS (`NotificationSyncModule.swift`, `SmsAndCallModule.swift`):** Surfaces native `UNUserNotificationCenter` banners with **Reply** & **Dismiss**, full multi-thread SMS/MMS inbox UI, and incoming call Answer/Decline controls.

---

### 7. Presentation Slide Remote, Media Controls & Virtual Camera/Mic Bridge

![Media Remote & Virtual A/V Bridge](docs/images/09-media-av-bridge.png)

- **Slide & Media Remote (`MediaAndRemoteModule.kt` / `.swift`):** Control Keynote, PowerPoint, or PDF slides (Next/Previous/Start/End + trackpad laser pointer), sync Now Playing metadata, and adjust macOS playback & volume from Android.
- **Virtual Camera & Mic (`VirtualAvBridge.kt` / `.swift`):** Captures Android Camera2 hardware H.264 1080p video (with front/rear switch & LED torch) and 48 kHz 16-bit PCM microphone audio, streaming to macOS preview and virtual audio/video sinks (such as BlackHole).

---

### 8. Find My Phone & Local Web Companion

![Find My Phone & Web Companion](docs/images/10-find-phone-web.png)

- **Find My Phone (`FindMyPhoneModule.kt` / `.swift`):** Rings your Android phone at maximum `STREAM_ALARM` volume even in Silent/DND mode, launches `FindMyPhoneAlertActivity` over the lockscreen, and strobes the rear CameraX LED flashlight.
- **Web Companion (`LocalWebCompanionServer.swift`, `web-companion/index.html`):** Serves a lightweight, session-token-authenticated portal on local port `47980` so iPhone, iPad, Linux, or Windows browsers can upload/download files and exchange clipboard snippets with your Mac via QR scan.

---

## Installation & Setup Guide

### Option A: Android Companion APK (`v2.5.0`)

1. Download or copy [`dist/DroidLink-v2.5.0-debug.apk`](dist/DroidLink-v2.5.0-debug.apk) to your Android 12+ phone (or build from source below).
2. Enable **Install unknown apps** for your file manager and install `DroidLink-v2.5.0-debug.apk`.
3. Open **DroidLink** → review **What's New in v2.5.0** → open **Settings** to grant:
   - **Notification Access** *(for Android 13+ sideloaded apps, tap **App Info → ⋮ → Allow restricted settings** first)*
   - **Camera** *(for fast QR pairing & Virtual Cam)*
   - **Phone / Contacts / SMS / Photos** *(optional, for Call/SMS continuity & Auto Photo Backup)*

### Option B: macOS App & `.dmg` (`Apple Silicon macOS 14+`)

1. Build on Apple Silicon Mac (requires Xcode / Swift 5.10+):
   ```bash
   cd macos
   swift test
   ./build.sh
   ```
2. Copy the built `DroidLink.app` to `/Applications/DroidLink.app` (or package a drag-and-drop `.dmg` via `hdiutil create` from your build staging folder).
3. Launch **DroidLink** from `/Applications`, click **Pair Phone** to show the `dl2://` QR code, and scan it with DroidLink on Android.

### Option C: USB ADB High-Speed Tunnel Setup

1. On Android: **Settings → About phone → tap Build number 7 times → Developer options → enable USB debugging**.
2. Connect your phone via USB-C cable and accept the **Allow USB debugging** RSA prompt.
3. DroidLink on macOS automatically runs `adb forward` on ports `47931` (Control WSS) and `47932` (Data TCP), prioritizing wired gigabit-class transfers with automatic Wi-Fi failover when unplugged.

### Building Android from Source

```bash
cd android
./gradlew testDebugUnitTest assembleDebug
```
*(On Termux ARM64, run `./android/build-termux.sh`.)*

---

## Keyboard Shortcuts & Ports Reference

### macOS Shortcuts (Continuity Dashboard & Slide Remote)

| Shortcut / Action | Context | Function |
|---|---|---|
| `⌘,` / Settings Tab | Dashboard Window | Open Settings, What's New & License Credits |
| `Esc` | Pairing / What's New Sheet | Dismiss active modal sheet |
| `→` / `Space` / `PageDown` | Presentation Remote | Advance slide in Keynote / PowerPoint / PDF |
| `←` / `PageUp` | Presentation Remote | Previous slide |
| `F5` / `Esc` (via Remote) | Presentation Remote | Start / End slideshow |

### Network Ports & Service Discovery

| Port / Service | Protocol | Plane | Purpose |
|---|---|---|---|
| `_droidlink._tcp` | Bonjour / NSD (mDNS) | Discovery | Zero-config LAN device discovery |
| `47921` | Mutual-TLS 1.3 WebSocket | Control (Wi-Fi) | Envelopes: auth, notifs, SMS, calls, media, clipboard, AV signaling |
| `47922` | Mutual-TLS 1.3 TCP | Data (Wi-Fi) | Chunked SHA-256 verified file & folder streams |
| `47923` | UDP Broadcast | Discovery | Subnet discovery fallback when mDNS multicast is filtered |
| `47931` | Mutual-TLS 1.3 WebSocket | Control (USB ADB) | Loopback `127.0.0.1:47931` forwarded control plane |
| `47932` | Mutual-TLS 1.3 TCP | Data (USB ADB) | Loopback `127.0.0.1:47932` forwarded high-speed file transfers |
| `47980` | Local HTTP + Token | Web Companion | Browser-based QR file & clipboard sharing (LAN only) |

---

## Troubleshooting

| Symptom | Likely Cause | Fix |
|---|---|---|
| **Phone & Mac don't see each other on Wi-Fi** | Guest Wi-Fi / AP client isolation or VPN blocking LAN | Connect both to the same non-isolated Wi-Fi SSID, or plug in USB-C with USB Debugging enabled |
| **Android 13+ blocks Notification Access toggle** | Android sideloaded "Restricted Settings" policy | Open Android **Settings → Apps → DroidLink → ⋮ (top right) → Allow restricted settings**, then re-enable Notification Access |
| **Reinstalled app shows certificate mismatch** | Old pinned X.509 fingerprint cached after reinstall | Tap **Reset & Re-Pair** in Settings (or scan the new `dl2://` QR code to atomically overwrite the pin) |
| **Android → Mac clipboard doesn't trigger in background** | Android 10+ restricts background `ClipboardManager` reads | Open DroidLink briefly, tap the **Sync Clipboard** Quick Settings Tile, or highlight text → **Send to Mac Clipboard** |
| **USB mode not activating** | USB Debugging disabled or RSA prompt unaccepted | Re-toggle **USB debugging** in Developer Options and tap **Always allow from this computer** |
| **Web Companion (`:47980`) unreachable from iPhone** | macOS Firewall blocking incoming local connections | Allow `DroidLink.app` in **System Settings → Network → Firewall** |

---

## Contributing & Community

Contributions, bug reports, protocol tests, and UI enhancements are always welcome!
Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request. By contributing to this repository, you agree that your submissions are governed by the same dual-license terms in [LICENSE](LICENSE).

---

## License, Attribution & Commercial Royalty Terms

**DroidLink v2.5.0** is created and maintained by **Vaibhav Tripathi** and released under the **[DroidLink Source-Available Dual License (v1.0)](LICENSE)**:

- **Free Personal, Educational & Non-Commercial Use:**
  You may freely view, fork, build, modify, and use DroidLink for personal, educational, academic research, and non-commercial purposes — provided you retain copyright notices and display `"Built with DroidLink by Vaibhav Tripathi"` in source files and UI credits.
- **Commercial Use & Royalty Licensing:**
  Any commercial distribution, paid/freemium app store release, SaaS/enterprise deployment, or OEM integration requires a separate Commercial License Agreement with **Vaibhav Tripathi**, including an agreed revenue-share/royalty and mandatory visible attribution (`"Powered by DroidLink — Created by Vaibhav Tripathi"`) in the derivative app's About/Credits screen and store listing. See [COMMERCIAL_LICENSE.md](COMMERCIAL_LICENSE.md) for details.
- **Third-Party Notices:** Standalone third-party open-source tools and adapted components retain their respective licenses in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
