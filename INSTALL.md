# DroidLink Installation & Setup Guide

Target hardware:
- **Computer**: Apple Silicon Mac (M1 / M2 / M3 / M4 / M5) running **macOS 14 Sonoma or newer**.
- **Phone**: Android 13+ smartphone (tested & built for **Motorola G82 5G** and newer).

---

## Step 1 — Install DroidLink on Android 13+

1. Copy [DroidLink-v1.0.0-debug.apk](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/dist/DroidLink-v1.0.0-debug.apk) to your Motorola G82 5G (or install via USB with `adb install -r dist/DroidLink-v1.0.0-debug.apk`).
2. Open **DroidLink** on your phone and go to the **Sync & Perms** tab:
   - Tap **Enable** next to **Notification Mirroring & Replies** → switch **DroidLink** ON in Android's *Notification access* screen (if Android 13 shows "Restricted setting" for a sideloaded APK: open **Settings → Apps → DroidLink → ⋮ (top-right) → Allow restricted settings**, then enable Notification access).
   - Tap **Enable** for **Foreground Service Status Banner**, **Incoming Call Alerts & Answer/Reject**, and **SMS Alerts & Inline Mac Replies**.
3. *(Optional, for Quick Settings 1-tap Clipboard push)*: Pull down Quick Settings on your Motorola G82 5G → tap the Pencil icon → drag **Sync Mac Clipboard** into your active tiles.

### Building the Android APK from Source

```bash
cd DroidLink/android
./gradlew testDebugUnitTest assembleDebug
# Output APK: app/build/outputs/apk/debug/app-debug.apk
```

---

## Step 2 — Build & Install DroidLink on Apple Silicon Mac

Copy the `DroidLink` repository folder to your MacBook and run `./build.sh` inside `macos/`:

```bash
cd DroidLink/macos
./build.sh
```

What `./build.sh` does automatically (no `sudo` required):
1. Compiles `DroidLink` (`swift build -c release`) using only native Apple frameworks (`SwiftUI`, `AppKit`, `Network`, `Security`, `CryptoKit`, `UserNotifications`, `CoreWLAN`, `ServiceManagement`).
2. Compiles the native Finder Share Extension (`DroidLinkShareExtension.appex`) and embeds it inside `DroidLink.app/Contents/PlugIns/`.
3. Downloads official Apple Silicon `scrcpy 5.0.1` and Google `adb 37.0.3`, verifying pinned **SHA-256 checksums** and Google's `EQHXZ8M8AV` Developer ID signature before placing them inside `DroidLink.app/Contents/Helpers/`. *(Or run `ENGINE=homebrew ./build.sh` to use Homebrew binaries.)*
4. Generates `AppIcon.icns`, signs inside-out with hardened runtime, installs `DroidLink.app` to `/Applications`, and registers the Finder Share Extension with `pluginkit`.

### Running the macOS Unit & Fuzz Test Suite

```bash
cd DroidLink/macos
swift test
```

---

## Step 3 — Pair Your Android & Mac (Once)

1. Launch **DroidLink** on your Mac (`open /Applications/DroidLink.app`). Its phone icon appears in your macOS menu bar.
2. Click the menu bar icon → **Pair Android Device (QR Code)…** (or **Open DroidLink Dashboard → Devices & Pairing**).
3. When macOS prompts *"Allow DroidLink to find devices on local networks?"*, click **Allow**.
4. On your Android phone, open **DroidLink** → tap **Scan Mac QR Code** → scan the QR code displayed on your Mac.
   - Both devices exchange and pin each other's ECDSA P-256 X.509 certificates over TLS.
   - From now on, whenever both devices are on the same Wi-Fi **or** connected by a USB-C cable, they discover and reconnect to each other automatically!

---

## Step 4 — Enable Screen Mirroring & USB High-Speed Transport

1. On your Motorola G82 5G: **Settings → About phone → tap Build number 7 times**.
2. Open **Settings → System → Developer options**:
   - Turn ON **USB debugging** (plug in USB-C once and tap **Allow** with *Always allow from this computer* checked).
   - For cable-free screen mirroring: turn ON **Wireless debugging**, then in Mac's DroidLink window switch to **Wireless ADB Pairing (Mirroring)** and scan the Wireless Debugging QR code!
3. Whenever USB-C is plugged in, DroidLink automatically prefers the **USB Tunnel (`adb forward`)** for both Continuity TLS streams and `scrcpy` lossless-grade 60 fps mirroring, and seamlessly falls back to Wi-Fi TLS when unplugged.

---

## Step 5 — Enable Finder Share Menu Integration

1. Right-click any photo, video, PDF, or document in **Finder** → **Share**.
2. Choose **DroidLink** (if not listed yet on macOS Sonoma/Sequoia, click **Edit Extensions…** in the Share menu and toggle **DroidLink** ON).
3. Select your Android device and click **Send to Android**.
