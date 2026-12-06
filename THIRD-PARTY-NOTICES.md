# Repository Attribution & Third-Party License Notices

DroidLink stands on the shoulders of the open-source ecosystem while strictly respecting every project's license obligations.

---

## 1. Divasdev / Phone Mirror (macOS Starter Foundation)

- **Repository**: https://github.com/Divasdev/phone-mirror
- **Author**: Copyright (c) 2026 Divas Sharma
- **License**: **MIT License**
- **Usage in DroidLink**:
  - Preserved and extended `ADB.swift`, `ProcessRunner.swift`, `ToolLocator.swift`, `Validation.swift`, `ScrcpyRunner.swift`, `StreamSettings.swift`, `ConnectionQuality.swift`, `MacNetwork.swift`, `PhoneFiles.swift`, `FileTransfers.swift`, `FileBrowser.swift`, `FilesWindow.swift`, `WirelessPairing.swift`, and `QuickShare*` modules in `macos/Sources/DroidLink/`.
  - All `UsageCount` and `UpdateCheck` network calls were removed so DroidLink has **zero telemetry by default**.

---

## 2. Genymobile / scrcpy (Screen Mirroring Engine)

- **Repository**: https://github.com/Genymobile/scrcpy
- **Authors**: Genymobile & Romain Vimont
- **License**: **Apache License 2.0**
- **Usage in DroidLink**:
  - Invoked as an unmodified external child process (`scrcpy-macos-aarch64-v5.0.1`) fetched via [fetch_engine.sh](file:///data/user/0/ai.antigem/files/home/projects/DroidLink/macos/Scripts/fetch_engine.sh) with pinned SHA-256 verification (`33611e51977a8289e2e124b220f727895181ef2eb9060e0987a4dc2db9cf0d6b`) or from Apple Silicon Homebrew (`/opt/homebrew/bin/scrcpy`).
  - Official `scrcpy` macOS builds include FFmpeg (LGPL 2.1+), SDL2 (zlib), libusb (LGPL 2.1), and dav1d (BSD 2-Clause); their license files are preserved inside `DroidLink.app/Contents/Resources/Engine/`.

---

## 3. Android Open Source Project — `adb` (Platform-Tools)

- **Repository**: https://android.googlesource.com/platform/packages/modules/adb
- **Author**: Google LLC / AOSP
- **License**: **Apache License 2.0**
- **Usage in DroidLink**:
  - Unmodified Google-signed binary (`platform-tools_r37.0.3-darwin.zip`, SHA-256 `df21339b9371fef9b19264404338dc686f59a88a1dce634b963da344909001d6`, verified against Google Developer ID `EQHXZ8M8AV`).

---

## 4. LocalSend (Architectural Reference Only)

- **Repository**: https://github.com/localsend/localsend
- **License**: **Apache License 2.0**
- **Usage in DroidLink**:
  - Studied for certificate-fingerprint peer identity pinning and session-guarded file upload flows. **Zero source code copied.**

---

## 5. KDE Connect Android (Architectural Reference Only — Strict GPL Compliance)

- **Repository**: https://github.com/KDE/kdeconnect-android
- **License**: **GPL v2 / GPL v3**
- **Usage in DroidLink**:
  - Studied strictly for public Android platform patterns (`NotificationListenerService` `RemoteInput` replies, `connectedDevice` foreground service declarations, and Android 10+ clipboard focus constraints).
  - **Zero GPL source code, classes, or protocol packets were copied or derived into DroidLink.** DroidLink implements its own clean-room protocol (`_droidlink._tcp` over TLS 1.3 WebSockets & TLS TCP streams) under MIT license.

---

## 6. Android Open-Source Libraries (Gradle Dependencies)

- **AndroidX Jetpack Compose, Material 3, Core-KTX, Activity, Lifecycle, Navigation, CameraX** — Google / AOSP (**Apache License 2.0**)
- **Kotlin Coroutines** — JetBrains (**Apache License 2.0**)
- **OkHttp 4.12.0** — Square, Inc. (**Apache License 2.0**)
- **Gson 2.11.0** — Google Inc. (**Apache License 2.0**)
- **ZXing Core 3.5.3** — ZXing Authors (**Apache License 2.0**)
