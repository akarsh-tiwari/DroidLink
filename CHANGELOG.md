# Changelog

All notable changes to **DroidLink** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [3.1.0] — 2026-12-29

**DroidLink v3.1.0** delivers **Mac Remote Desktop & Headless Mac mini Mode (`FEAT-23`)**, an **In-App GitHub Release Notifier & Verified Updater (`FEAT-24`)**, direct **Tailscale / WireGuard Mesh VPN routing (`FEAT-11`)**, **Sidecar Extended Display & Universal Control (`FEAT-4` / `FEAT-5`)**, **Biometric Mac `sudo` / SSH approvals (`FEAT-8`)**, **Smart Eco Power & Privacy Shield (`FEAT-12` / `FEAT-18`)**, and **Current-Version-Only Post-Update Notes** across Android and macOS.

### Added

- **Mac Remote Desktop & Headless Mac mini Mode (`FEAT-23`):** Fullscreen Android client (`MacRemoteDesktopActivity` / `MacRemoteDesktopModule`) and macOS host (`MacRemoteDesktopManager`) for controlling a Mac or headless Mac mini over mTLS 1.3 with Trackpad and Direct Touch modes, resolution presets, dynamic virtual display support, Privacy Curtain blackout, and optional Mac audio streaming.
- **In-App GitHub Release Notifier & Verified Updater (`FEAT-24`):** Zero-telemetry public GitHub Releases checker (`GitHubAppUpdater` on Android & macOS) with SHA-256 checksum verification (`SHA256SUMS.txt`), current-release-only preview notes, in-place APK update flow on Android, and automatic pause when `lanOnlyStrictMode` is enabled.
- **Direct Tailscale & WireGuard Mesh VPN Routing (`FEAT-11`):** `VpnPeerEndpointResolver` classifies and prioritizes USB Direct, Local LAN, Tailscale, and WireGuard / `tun` / `utun` peers while unconditionally rejecting known cloud relay/TURN markers and honoring `lanOnlyStrictMode`.
- **Sidecar Extended Display & Universal Control (`FEAT-4` / `FEAT-5`):** Hardware HEVC extended display with stylus pressure (`SidecarDisplayActivity`, `SidecarVirtualDisplayManager`) and cross-screen cursor/keyboard sharing (`UniversalControlReceiver`, `UniversalControlManager`).
- **Biometric Mac `sudo` / SSH Approvals (`FEAT-8`):** Single-use 30-second challenge approval flow (`RemoteAuthPromptActivity`, `BiometricAuthSocketServer`) bound by hardware-backed ECDSA P-256 signatures over mTLS 1.3.
- **Smart Eco Power, Privacy Shield, Offline Queue & Diagnostics (`FEAT-12`, `FEAT-17`, `FEAT-18`, `FEAT-19`):** Event-driven idle efficiency, sensitive-app blackout exclusions, tamper-evident local audit logs, offline queueing, smart OTP auto-fill, and 1-click redacted diagnostic bundles.
- **Release Verification Checklist:** Added [`docs/RELEASE_CHECKLIST_v3.1.0.md`](docs/RELEASE_CHECKLIST_v3.1.0.md) for real-device M4 MacBook Air / Mac mini and Android release checks.

### Changed

- **Current-Version-Only Post-Update "What's New":** Removed all legacy `v2.x` / `v2.5.0` / `v3.0.0` entries from in-app post-update sheets on both Android (`WhatsNewSheet.kt` + `@string/whats_new_*`) and macOS (`WhatsNewView.swift`). Post-update dialogs now display **only** the `v3.1.0` highlights once per version via `lastSeenWhatsNewVersion` in `SharedPreferences` / `UserDefaults`.
- **Version Sync:** Aligned macOS `Info.plist`, `Resources/Info.plist`, `ShareExtension-Info.plist`, `DroidLinkCameraExtension-Info.plist`, and `DroidLinkAudioDriver/Info.plist` to `3.1.0` (`310`) matching Android `versionName = "3.1.0"` (`versionCode = 310`) and `DroidLinkCore` `DroidLinkAppMetadata.appVersion = "3.1.0"`.

---

## [3.0.0] — 2026-12-22

**DroidLink v3.0.0** is a ground-up **Zero-Developer-Options** architectural overhaul across **Android (12–15)**, **macOS (14+ Apple Silicon)**, **iOS (16+ iPhone & iPad)**, **`DroidLinkCore`**, and the **Local Web Companion (`:47980`)** — delivering 60/120 FPS Zero-ADB hardware screen mirroring with internal audio & Finder Drag-and-Drop, a 4-Mode Zero-Dev Multi-Network transport engine, encrypted mTLS 1.3 media pipelines, studio-grade unity-gain `tanh` soft-limiter audio DSP, the Continuity v3 Suite (Handoff, Mac Quick Actions, Smart 2FA OTP Auto-Bridge, Shared Focus Timer), and airtight Android R8 obfuscation.

### Added

- **Zero-ADB Pro Screen Mirroring & Remote Control (Default Mode — Phase 1 & Phase 2):**
  - Android `ScreenMirrorService` (`foregroundServiceType="mediaProjection"`) streaming hardware H.264 (`MediaCodec`) at **60 / 120 FPS** (up to 24 Mbps) with live `DisplayListener` orientation reconfiguration and Android 10+ internal audio capture (`AudioPlaybackCaptureConfiguration` over `"DLA3"` frames) — **no Developer Options or USB Debugging required**.
  - Android `DroidLinkAccessibilityService` executing low-latency remote taps, drags, scrolls, text input, and global navigation (`Back`, `Home`, `Recents`, `Notifications`, `Lock`) via `dispatchGesture()` and `performGlobalAction()`.
  - macOS `ZeroAdbMirrorReceiver` + `ZeroAdbMirrorWindow` using zero-copy Metal-backed `AVSampleBufferDisplayLayer`, `AVAudioEngine` internal audio playback, live `60Hz / 120Hz`, `Fit / Fill / 1:1`, `Rotate 90°`, `Mute` toolbar, Finder→Android `.onDrop(of: [.fileURL])`, and Android→Mac `.onDrag` chip.
  - Legacy `adb` / `scrcpy` preserved strictly as an optional power-user mode.
- **4-Mode Zero-Developer-Options Multi-Network Engine (Phase 2):**
  - `MultiNetworkTransportManager` (Android & macOS) automatically ranking and failing over across **USB Tethering (RNDIS/ECM)**, **Direct Wi-Fi LAN / Routerless `LocalOnlyHotspot` & Wi-Fi Direct QR (`WIFI:T:WPA;...`)**, **Mesh VPN (Tailscale / WireGuard)**, and **RFC 5389 STUN / ICE UDP hole-punching**.
- **Continuity v3 Productivity Suite (Phase 4 — Android, macOS, iOS):**
  - **Cross-Device Handoff (`HANDOFF_ACTIVITY` / `HANDOFF_RESUME`):** Instant 5-minute TTL browser URL and text-draft continuation across Android (`ContinuityV3Module`), macOS (`ContinuityV3Manager` + Menu Bar banner), and iOS (`SharedContinuityV3Controller`).
  - **Allowlisted Mac Quick Actions (`MAC_ACTION_EXEC` / `MAC_ACTION_RESULT`):** Remote triggers for **Lock Mac**, **Sleep Display**, native IOKit **Keep Awake (Caffeine)**, **Mac Screenshot → Phone**, **Mute Audio**, **Dark Mode**, and **Open Link** — validated against a strict allowlist with zero arbitrary shell execution.
  - **Smart Ephemeral 2FA OTP Auto-Bridge (`OTP_CODE_BRIDGE`):** Local `OtpCodeExtractor` hooked into `NotificationSyncModule` to stream verification codes over mTLS with a 90-second auto-expiry and macOS `TransientType`/`ConcealedType` pasteboard copy.
  - **Bidirectional Shared Focus / Pomodoro Timer (`FOCUS_TIMER_SYNC`):** Live synchronized countdown across phone and Mac with optional auto-DND engagement.
- **Android 13–15 Sideload Restricted Settings Helper (Phase 3):**
  - Guided `RestrictedSettingsHelperCard` walking sideloaded installs directly through `App Info → ⋮ → Allow restricted settings` to unlock Accessibility and Notification Access smoothly.
- **Pro Virtual Webcam Controls & iOS Reverse Audio Parity (Phase 3):**
  - Added `1080p60` preset, zoom (`1.0x–8.0x`), exposure compensation, tap-to-focus metering (`FocusMeteringAction`), orientation lock, and torch controls across `ProtocolV2`, `CameraXWebcamStreamer`, `VirtualAvBridge.kt`, and `VirtualAvBridge.swift`.
  - Added shared Swift `ReverseAudioReceiver` in `DroidLinkCore` (matching the 20-byte `0xD2` UDP protocol) wired into `IOSConnectionManager` for Mac-to-iPhone/iPad audio playback.
- **Smart Two-Way Folder Sync Engine (Phase 3):**
  - Added `FolderSyncPlanner` with SHA-256 delta-deduplication (skipping identical content despite mtime skew) and deterministic conflict strategies (`KEEP_NEWEST`, `KEEP_BOTH_RENAMED`, `PREFER_ANDROID`, `PREFER_MAC`).
- **GitHub Actions CI/CD Workflows (Phase 6):**
  - Added `android-ci.yml` (JVM unit tests + Debug + R8 Release verification), upgraded `swift.yml` (`DroidLinkCore`, `macos`, and C11 CoreAudio driver checks), and added `release-v3.yml` (tag-driven Android + macOS release packaging with GitHub Actions Secrets and SHA-256 checksums).

### Changed

- **Wireless File Transfer Reliability (Phase 1):** Fixed infinite `"Sending..."` hangs when ADB (`127.0.0.1:47932`) is off by immediately falling back to direct Mac Wi-Fi LAN IPs (`47926` / `47921`) with strict 10-second socket connect/write timeouts and actionable error messages.
- **Android 14/15 Foreground Service Stability (Phase 1):** Properly declared and promoted foreground service types (`connectedDevice|dataSync|camera|microphone|mediaPlayback` and dedicated `mediaProjection`) with `WakeLock` protection so active streams survive screen lock.
- **Clean Real Host Discovery (Phase 3):** Removed all hardcoded `"Home Mac"` / `"Office Mac"` mock placeholders across Android, macOS, and iOS UIs in favor of real live host profiles and clean empty-state pairing CTAs.
- **Unity-Gain Audio DSP Soft-Limiter (Phase 2 & Phase 3):** Applied transparent unity-gain staging (`[-0.85, +0.85]`) + smooth `tanh`/`tanhf` soft-limiting (and NaN/Inf sanitization) across Android screen-mirror audio, Android Virtual Mic capture, macOS `DroidLinkAudioDriver.c` CoreAudio HAL input, and iOS `ReverseAudioReceiver`.

### Security

- **Encrypted Virtual Webcam & Mirroring Streams (Phase 1):** Upgraded Virtual Webcam (`:47924`) and Screen Mirror (`:47925`) from plaintext sockets to mandatory mTLS 1.3 across Android and macOS.
- **Hardened Local Web Companion (`:47980`) (Phase 1):** Replaced manual JSON string interpolation with `JSONEncoder`, added one-time session PIN / QR token authentication (`?token=...`) on all endpoints, and switched file uploads to constant-memory chunked streaming.
- **Airtight Android R8 Obfuscation & Secret Hygiene (Phase 5):** Hardened `proguard-rules.pro` for `kotlinx.serialization`, Gson, Room DB, CameraX, ML Kit, MediaProjection, AccessibilityService, Glance Widgets, WorkManager, mTLS, and JNI; removed hardcoded keystore password fallback in `android/app/build.gradle.kts`.

---

## [2.5.0] — 2026-12-13

**DroidLink v2.5.0** is a landmark cross-platform Continuity release spanning **Android (12–15)**, **macOS (14+ Apple Silicon)**, and **iOS (16+ iPhone & iPad)** — powered by a shared `DroidLinkCore` Swift Package, `protocolVersion: 2`, hardware-backed Mutual-TLS 1.3, zero-driver macOS Virtual Camera & Virtual Mic extensions, BLE proximity continuity, and a unified Obsidian-Slate & Alabaster native design language.

### Added

- **Cohesive Native Continuity UI (Phase 5 — Android, macOS, iOS):**
  - Unified Obsidian-Slate dark design system (`#0B0F17` canvas, `#131A26` elevated bento cards, `#1E293B` 1px hairline borders, `#10B981` emerald live indicators, `#38BDF8` sky-blue active highlights) with automatic Light/Dark mode adaptation across Jetpack Compose (Material 3), macOS SwiftUI translucent windows, and iOS SwiftUI.
  - Scannable **Bento Dashboard** across all three platforms featuring Live Phone Feed / Webcam card, Parallel Multi-Stream Transfer card (`S1`–`S6` per-stream progress + `SHA-256` verification badge), Multi-Mac Profile Switcher (`Home Mac` / `Office Mac`), Device Health & Storage Canvas/Ring gauge, and 2×2 Quick Action tiles (`Trackpad`, `Send File`, `Quick Notes`, `Find My Mac`).
  - **Floating Continuity Pill Banners** for live BLE Proximity (`"Chipkao-Transfer: Ready • Tap to Send"`), Live Screenshot Auto-Push (`"Open • Copy • Dismiss"`), and Focus ↔ Do Not Disturb bidirectional sync state.
- **Native macOS Virtual Webcam (`CoreMediaIO` Camera System Extension — Feature #1):**
  - System extension (`com.droidlink.macos.camera-extension`) with zero-copy shared-memory IPC (`SharedFrameIPC`) exposing `"DroidLink Virtual Camera"` natively in Zoom, Google Meet, Microsoft Teams, OBS, and Photo Booth.
  - Android CameraX hardware H.264 (`MediaCodec`) encoder with live resolution/orientation switching and LED torch toggle.
- **Native macOS Virtual Microphone (`CoreAudio` HAL `AudioServerPlugIn` — Feature #10):**
  - Built-in C11 CoreAudio HAL driver (`DroidLinkAudio.driver`) using a lock-free shared ring buffer (`DroidLinkAudioSharedRing.h`) exposing `"DroidLink Virtual Mic"` (48 kHz) in macOS Sound Input with **zero third-party virtual audio cables (no BlackHole required)**.
- **BLE Proximity "Chipkao-Transfer" & Biometric Auto-Lock/Unlock (Features #2 & #15):**
  - Zero-location Android 12+ BLE (`BLUETOOTH_SCAN` with `neverForLocation`) + macOS/iOS CoreBluetooth rotating 15-minute cryptographic HMAC beacons (anti-tracking).
  - Exponential Moving Average (EMA) RSSI smoothing and hysteresis state machine powering near-field `"Chipkao-Transfer"` (`0.3m • Tap to Send`) and walk-away Auto-Lock (`<-82 dBm` for 12s) + biometric-gated Auto-Unlock (`BiometricPrompt` + single-use cryptographic nonce challenge-response).
- **Parallel 4–6 Stream Chunked Transfer Engine with Pause/Resume & History (Feature #3):**
  - Striped multi-stream mTLS TCP transfer engine (`47922` / `47932`) with persistent chunk bitmaps (Room on Android, SQLite3 on macOS/iOS), Pause/Resume across disconnects, per-chunk + final `SHA-256` integrity verification, live speed/ETA telemetry, and searchable transfer history.
- **Per-App Notification Filtering & Rich Inline Notification Actions (Features #4 & #14):**
  - Granular allow/block rules per Android launcher package (Play-compliant `<queries>`), synced with macOS `UNUserNotificationCenter` actions (**Reply**, **Mark as Read**, **Archive**, **Dismiss**).
- **Mac Dialer & Synced Call Log (Feature #5):**
  - Native macOS dialpad and synchronized Incoming / Outgoing / Missed call history with instant call initiation, answer, and decline controls on paired Android phones.
- **Wireless Precision Trackpad & Keyboard with macOS Shortcut Bar (Feature #6):**
  - Full-screen low-latency touch trackpad on Android and iOS supporting 1-finger move/tap, 2-finger scroll/right-click, pinch-to-zoom, 3-finger Mission Control, plus a quick macOS modifier bar (`Cmd+C`, `Cmd+V`, `Cmd+Tab`, `Esc`, Spotlight).
- **Android Material You Home-Screen Widget (Feature #7):**
  - Jetpack Glance adaptive widget (`DroidLinkGlanceWidgetReceiver`) with 1-tap **Send File**, **Push Clipboard**, **Ring Mac**, live connection indicator, and phone/Mac battery status.
- **Bidirectional Focus ↔ Do Not Disturb Sync (Feature #8):**
  - Real-time synchronization between macOS Focus states and Android Do Not Disturb (`ACCESS_NOTIFICATION_POLICY`) with loop-prevention sequence tokens.
- **Reverse Audio Streaming — Mac to Phone (Feature #9):**
  - Low-latency macOS `ScreenCaptureKit` audio-only capture streamed over local LAN/USB to Android phone speakers or earphones with live latency telemetry and volume control.
- **Battery Health Alert (<15%) & Android Storage Breakdown Dashboard (Feature #11):**
  - Discharge-cycle-throttled low-battery critical alerts on Mac (`<15%`, resets when charging or `>=20%`) alongside categorized Android storage gauges (Photos/Videos, Apps, Documents, System, Free).
- **Universal Clipboard Pinned Snippets & Cross-Device File Copy-Paste (Feature #12):**
  - Persistent pinned clipboard items and lightweight file copy-paste cards (`<= 25 MB` auto-push) with strict concealed/sensitive clip exclusion.
- **Find My Mac (Feature #13):**
  - One-tap `"Ring My Mac"` trigger from Android/iOS launching a full-screen macOS chime overlay (`"Found It / Stop"`) that overrides muted volume safely.
- **Live Screenshot Auto-Push (Feature #16):**
  - Automatic detection of new Android screenshots via `MediaStore` observer with instant macOS corner preview toast (**Open**, **Copy**, **Save**, **Dismiss**).
- **Multi-Mac Pairing & Instant Profile Switcher (Feature #17):**
  - Independent mTLS certificate pins and connection profiles (e.g., `Home Mac`, `Office Mac`) with isolated Keystore/Keychain trust records and instant switching.
- **Shared Real-Time Quick Notes / Scratchpad (Feature #18):**
  - Conflict-resilient real-time scratchpad synchronized across Android, macOS, and iOS with local offline persistence.
- **Scheduled Nighttime Auto Photo Backup (Feature #19):**
  - Incremental photo backup scheduled during user-configurable quiet hours (default `11:00 PM – 6:00 AM`) constrained strictly to unmetered Wi-Fi + charging (`WorkManager` on Android, `BGProcessingTask` on iOS).
- **Native SwiftUI iOS Companion App & Share Extension (Feature #20):**
  - Dedicated iPhone & iPad app (`ios/DroidLinkiOS`) + Share Extension (`DroidLinkiOSShareExtension`) built on the shared `DroidLinkCore` Swift Package with App Group transfer spooling and honest OS-scoped capabilities.
- **Automated Visual Showcase Pipeline & Repository Documentation:**
  - Added `scripts/generate_showcase_assets.py` generating 20 crisp `1280×720` dark-mode PNG previews in `docs/assets/features/`.
  - Added comprehensive `docs/ARCHITECTURE.md`, `docs/PERMISSIONS.md`, updated `README.md`, `SECURITY.md`, and `.github/` Issue & PR templates.

### Changed

- Upgraded cross-platform wire schema to **`protocolVersion: 2`** (`protocol/protocol-spec-v2.json`) with typed envelopes for multi-stream transfer control, BLE proximity challenges, Focus/DND sync, reverse audio, quick notes, multi-Mac profiles, and virtual A/V signaling.
- Refactored macOS and iOS shared networking, cryptography, pairing, proximity, and transfer state machines into the standalone **`DroidLinkCore`** Swift Package (`DroidLinkCore/Package.swift`).
- Upgraded macOS build script (`macos/build.sh`) to compile and inside-out codesign `DroidLink.app`, `DroidLinkShareExtension.appex`, `com.droidlink.macos.camera-extension.systemextension`, and `DroidLinkAudio.driver` in a single pipeline.
- Expanded `AutoReconnectEngine` with USB ADB (`127.0.0.1:47931/47932`) priority failover, Bonjour/NSD (`_droidlink._tcp`), UDP subnet discovery (`47923`), and multi-Mac profile awareness.

### Security

- Enforced **mandatory Mutual-TLS 1.3** (`needClientAuth = true`) with hardware-backed `ECDSA P-256` keys (`AndroidKeyStore` on Android, Secure Keychain on macOS/iOS) and strict 64-character `SHA-256` DER certificate pinning per paired host.
- Implemented **15-minute rotating BLE HMAC-SHA256 proximity beacons** derived from pairwise shared secrets so third-party BLE scanners cannot track or correlate devices across sessions.
- Gated **BLE Auto-Unlock** behind a single-use cryptographic nonce with strict TTL (`30s`) signed only after hardware-backed `BiometricPrompt` / user presence verification.
- Hardened incoming file transfers against path traversal (`..`, symlinks, null bytes, Unicode bidi overrides), enforced non-destructive `O_EXCL` collision renaming, streaming `SHA-256` verification, and macOS `LSQuarantineTypeOtherDownload` tagging.
- Preserved strict zero-cloud, zero-telemetry architecture with private RFC 1918 LAN and USB loopback (`127.0.0.1`) IP validation.

### Architecture

- **Android (`android/`):** Kotlin + Jetpack Compose (Material 3), CameraX + ML Kit QR, Room DB for resumable chunk bitmaps & quick notes, WorkManager for scheduled Wi-Fi/charging backups, Jetpack Glance widget, Foreground Services (`connectedDevice|dataSync`).
- **macOS (`macos/`):** Swift 5.10 + SwiftUI + AppKit (`NSVisualEffectView`), `CoreMediaIO` Camera Extension, `CoreAudio` C11 HAL AudioServerPlugIn, `ScreenCaptureKit` audio capture, `Network.framework` mTLS server, SQLite3 persistence.
- **iOS (`ios/`):** Swift 5.10 + SwiftUI (`TabView` on iPhone, `NavigationSplitView` on iPad), `DroidLinkiOSShareExtension` with App Group spooling, `XcodeGen` (`ios/project.yml`).
- **Shared Swift Core (`DroidLinkCore/`):** Modular Swift Package (`IPC`, `Pairing`, `Productivity`, `Protocol`, `Proximity`, `Security`, `Transfer`, `Transport`) shared by macOS and iOS with full `swift test` coverage.

---

## [2.0.0] — Earlier Milestone

- Introduced initial Mutual-TLS 1.3 control (`47921`) and data (`47922`) planes with `dl2://` QR pairing and USB ADB forwarding (`47931`/`47932`).
- Added initial macOS Menu Bar popover, Android Material 3 dashboard, Universal Clipboard history, notification mirroring, SMS/Call relay, Slide Remote, Find My Phone, and local Web Companion (`:47980`).
