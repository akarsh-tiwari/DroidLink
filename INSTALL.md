# DroidLink v3.0.0 — Installation & Zero-Developer-Options Setup Guide

Supported platforms:
- **Mac:** Apple Silicon Mac (M1 / M2 / M3 / M4+) running **macOS 14 Sonoma or newer**.
- **Android:** **Android 12–15** smartphone or tablet (**no Developer Options or USB Debugging required**).
- **iPhone / iPad:** **iOS 16+** companion app built on shared `DroidLinkCore`.

---

## Step 1 — Install DroidLink on Android (Zero Developer Options)

1. Download the signed `DroidLink-v3.0.0.apk` from **GitHub Releases** (or build from source below) and install it on your Android device.
2. Open **DroidLink** on your phone:
   - On **Android 13–15 sideloaded installs**, the built-in **Restricted Settings Helper** card guides you in two taps: **App Info → ⋮ (top-right) → Allow restricted settings**, then enable **Accessibility Service** (for Zero-ADB remote touch/keyboard control) and **Notification Access** (for Notification Mirroring & Ephemeral 2FA OTP Auto-Bridge).
   - Grant **Camera** and **Microphone** if you plan to use the encrypted 1080p60 Virtual Webcam & Virtual Mic.
3. *(Optional Quick Settings Tile)*: Pull down Android Quick Settings → tap the Pencil icon → add **Sync Mac Clipboard**.

### Building Android from Source

```bash
# Run all JVM unit tests and assemble Debug + R8-hardened Release APKs
./gradlew :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease
```

---

## Step 2 — Build & Install DroidLink on Apple Silicon Mac

```bash
cd macos
swift test
./build.sh
```

What `./build.sh` builds automatically:
1. Compiles `DroidLink.app` (SwiftUI + AppKit + Metal `AVSampleBufferDisplayLayer` Zero-ADB Mirroring + `Network.framework` mTLS 1.3 + Local Web Companion `:47980`).
2. Compiles and embeds the **Finder Share Extension** (`DroidLinkShareExtension.appex`), **CoreMediaIO Virtual Camera System Extension**, and **CoreAudio HAL Virtual Mic** (`DroidLinkAudio.driver` with unity-gain `tanhf` soft-limiter).
3. Installs to `/Applications/DroidLink.app` (or set `INSTALL=0 ./build.sh` to keep outputs under `macos/build/`).

---

## Step 3 — Pair Your Phone & Mac (Once)

1. Launch **DroidLink** on your Mac (`open /Applications/DroidLink.app`) and allow Local Network access when macOS prompts.
2. Click the Menu Bar icon → **Pair Device (QR Code)**.
3. On Android (or iOS), tap **Pair New Mac** and scan the `dl2://` QR code on your Mac.
   - Both devices pin each other's hardware-backed `ECDSA P-256` X.509 `SHA-256` fingerprints for mandatory **mTLS 1.3**.
   - Reconnection is automatic across **USB Tethering**, **Direct Wi-Fi / Hotspot QR**, **Tailscale / WireGuard VPN**, and **P2P STUN/ICE**.

---

## Step 4 — Zero-ADB 60/120 FPS Screen Mirroring & Continuity v3

1. In the macOS Menu Bar popover, click **Mirror Screen** (Zero-ADB mTLS).
2. Approve the Android screen capture prompt (`MediaProjection`). Your phone streams hardware H.264 at 60/120 FPS with optional internal audio and full Finder Drag-and-Drop directly to your Mac—**with Developer Options completely OFF**.
3. Use the **Continuity v3 Suite** card on Android or the macOS Menu Bar for **Cross-Device Handoff**, **Mac Quick Actions** (Lock, Keep Awake, Mac Screenshot, Mute, Dark Mode), **Smart 2FA OTP Auto-Bridge**, and **Shared Focus Timer**.

---

## Step 5 — Optional Power-User Modes

- **Optional USB/Wireless ADB (`scrcpy`):** Power users who prefer `scrcpy` can still switch to it directly from the macOS Mirror window toolbar (`Switch to scrcpy`).
- **Local Web Companion (`:47980`):** Access file uploads, clipboard, and Quick Notes from any browser on your LAN using the one-time session PIN / QR token displayed in DroidLink on your Mac.
