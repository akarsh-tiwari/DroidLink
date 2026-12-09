# DROIDLINK `v1.2.1`

> **Your Android. Your Mac. One Ecosystem.**

DroidLink is a native **macOS + Android 13+ Continuity Ecosystem** engineered for Apple Silicon Macs (M1–M5) and modern Android smartphones. It brings an AirDrop-, Universal Clipboard-, Notification/Call/SMS Continuity-, and iPhone-Mirroring-caliber experience to Android + macOS using **100% public Apple and Android APIs, mutual-TLS encryption, and zero cloud accounts or telemetry**.

---

## What's New in v1.2.1

- **Sub-Second QR & Zero-QR Nearby Pairing**: Compact QR payload, `280x280pt` pure white card with `24pt` quiet zone, CameraX `720p` center-crop QR scanner with torch & haptics, plus Bonjour (`_droidlink._tcp`) + UDP subnet (`47923`) 1-tap nearby pairing.
- **Reliable Auto-Reconnect & Clean Re-Pairing**: Persistent trusted device store, clean certificate overwrite on re-pair, `hello_untrusted` escalation, and `2s -> 4s -> 8s` dual-engine auto-reconnect (mDNS + cached IP + USB).
- **AirDrop-Grade Sharing**: Nearby device radar with circular nodes, Accept/Decline banner with Auto-Accept toggle, recursive folder streaming, image thumbnails, live `MB/s` & ETA, and 1-tap **Send Clipboard** / **Latest Screenshot** handoff.
- **Apple Continuity UI**: Translucent macOS Menu Bar popover (`NSVisualEffectView` / `.ultraThinMaterial`) & Continuity Dashboard + refined Material 3 Android dark (`#0B0F17`) & light (`#F8FAFC`) theme.

---

## Key Capabilities

| Continuity Module | macOS Native Implementation | Android 13+ Native Implementation |
|---|---|---|
| **Auto Discovery & Pairing** | `Network.framework` Bonjour (`_droidlink._tcp`), QR + 6-digit SAS verification, Keychain X.509 pinning | `NsdManager` (`_droidlink._tcp.`) + `MulticastLock`, CameraX + ZXing QR scanner, Android Keystore ECDSA P-256 |
| **USB + Wi-Fi Seamless Link** | Automatic `adb forward` USB preference (`127.0.0.1:47931/47932`) with instant Wi-Fi TLS failover | Dual inbound `SSLServerSocket` (`47921/47922`) + outbound `OkHttp` TLS WebSocket with auto-reconnect |
| **AirDrop-Like File Sharing** | TLS TCP binary stream (`SHA-256` verified), Finder Share Extension (`.appex`), `/sdcard` promise drag-out, Quick Share receiver | Multi-file picker, native Android Share Sheet (`ACTION_SEND` / `SEND_MULTIPLE`), `Downloads/DroidLink` collision-safe receiver |
| **Universal Clipboard** | `NSPasteboard` text + optional PNG sync, concealed password-manager exclusion, SHA-256 loop guard | `ClipboardManager` background write, foreground auto-read, `ACTION_PROCESS_TEXT`, Quick Settings Tile, `EXTRA_IS_SENSITIVE` guard |
| **Notification Sync** | `UserNotifications` (`UNUserNotificationCenter`) with inline `Reply` and remote `Dismiss` | `NotificationListenerService` + `RemoteInput` `PendingIntent` execution + bidirectional dismissal |
| **Calls, SMS & Battery** | Incoming/missed call banners (`Answer`/`Decline`), SMS inline replies, menu bar battery % + thermal & low-battery alerts | `TelephonyCallback` + `ContactsContract` caller lookup + `TelecomManager`, `SMS_RECEIVED` + `SmsManager`, `BatteryManager` |
| **Screen Mirroring** | Bundled SHA-256-verified `scrcpy 5.0.1` PTY runner, H.264 HW encoder auto-detection, Pocket Mode, audio, UHID keyboard, recording | USB debugging & Android 11+ QR Wireless debugging |

---

## Platform Restrictions & Legitimate Engineering Alternatives

DroidLink never touches private Apple frameworks or undocumented private protocols. Where macOS or Android enforce OS-level restrictions, DroidLink implements the closest legitimate native mechanism:

1. **Android 10+ Background Clipboard Reading**:
   - *Restriction*: Android prohibits background services from reading `ClipboardManager` without window input focus.
   - *DroidLink Solution*: Mac → Android clipboard writes work automatically in the background. Android → Mac clipboard sync runs automatically whenever DroidLink enters the foreground, **plus** 1-tap anywhere via Android's floating text-selection menu (**Send to Mac Clipboard** / `ACTION_PROCESS_TEXT`), the **Sync Mac Clipboard** Quick Settings Tile, and the persistent foreground notification button (which launches a zero-UI focus trampoline `ClipboardSyncActivity` to read and sync cleanly).
2. **Cellular Call Audio Routing**:
   - *Restriction*: Public macOS/Android APIs do not expose third-party Bluetooth Hands-Free Profile (HFP) audio sink routing without custom Bluetooth pairing roles.
   - *DroidLink Solution*: Displays instant incoming/missed call banners with caller contact names on Mac, supports answering (speaker/handset on phone) and declining calls when `ANSWER_PHONE_CALLS` is granted, and offers instant SMS quick-replies from Mac.
3. **Apple Proprietary Handoff / AirDrop**:
   - *Restriction*: Apple's BLE/AWDL AirDrop and iCloud Handoff protocols are private to Apple devices.
   - *DroidLink Solution*: Uses Bonjour (`_droidlink._tcp`) + native Finder Share Extension (`com.apple.share-services`) + local `NSUserActivity` (`isEligibleForHandoff = false`) + built-in Google **Quick Share** (`_FC9F5ED42C8A._tcp`) receiver on macOS!

---

## Project Layout

- [protocol/protocol-spec.json](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/protocol/protocol-spec.json) — Canonical wire protocol specification, ports, limits, and framing.
- [macos/](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/macos) — Complete SwiftUI + AppKit macOS Menu Bar app, Continuity Dashboard, and Finder Share Extension (`DroidLinkShareExtension.appex`).
- [android/](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/android) — Complete Kotlin + Jetpack Compose + Material 3 Android 13+ companion app.
- [dist/DroidLink-v1.2.1-debug.apk](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/dist/DroidLink-v1.2.1-debug.apk) — Compiled & tested Android v1.2.1 APK artifact.
- [INSTALL.md](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/INSTALL.md) — Step-by-step installation, pairing, and permission guide.
- [SECURITY.md](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/SECURITY.md) — Mutual TLS, Keychain/Keystore, path validation, and threat model documentation.
- [THIRD-PARTY-NOTICES.md](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/THIRD-PARTY-NOTICES.md) — Open-source attribution and license compliance notices.
- [TESTING_REPORT.md](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/TESTING_REPORT.md) — Phase-by-phase build, unit test, mutual-TLS integration test, and verification results.

---

## Quick Build

```bash
# macOS (Apple Silicon)
cd macos && swift test && ./build.sh

# Android
cd android && ./gradlew testDebugUnitTest assembleDebug
```
