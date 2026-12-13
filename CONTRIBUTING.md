# Contributing to DroidLink

Thank you for your interest in improving **DroidLink**! Community bug reports, protocol improvements, UI refinements, and platform integrations are warmly welcomed.

---

## 1. Contributor License Terms

By submitting a pull request, patch, issue snippet, or documentation update to this repository, you agree that:

1. Your contribution is your original work (or you have the legal right to submit it); and
2. Your submitted contribution is licensed to **Vaibhav Tripathi** and all downstream users under the **DroidLink Source-Available Dual License (v1.0)** ([LICENSE](LICENSE)), allowing both free personal/non-commercial distribution and commercial licensing under [COMMERCIAL_LICENSE.md](COMMERCIAL_LICENSE.md).

---

## 2. How to Contribute

1. **Fork & Branch:** Fork the repository and create a focused branch from `main` (e.g., `feat/webrtc-h264-tuning` or `fix/usb-reconnect-backoff`).
2. **Keep Protocol Parity:** Any wire message change must update:
   - `protocol/protocol-spec-v2.json`
   - `macos/Sources/DroidLink/Protocol/ProtocolV2.swift`
   - `android/app/src/main/java/com/droidlink/app/protocol/ProtocolV2.kt`
3. **Respect Security Boundaries:**
   - Never bypass mutual-TLS 1.3 certificate pinning (`47921`/`47931` WebSocket and `47922`/`47932` TCP).
   - Never add cloud relays, analytics, or telemetry SDKs.
   - Sanitize all file paths and filenames against traversal (`..`, symlinks, null bytes).
4. **Verify Locally Before Opening a PR:**
   - **Android:** `cd android && ./gradlew testDebugUnitTest assembleDebug`
   - **macOS:** `cd macos && swift test && ./build.sh`
5. **Submit Pull Request:** Describe the problem, the root cause, platforms tested, and any screenshots or logs.

---

## 3. Bug Reports & Feature Requests

When filing an issue, please include:
- **App Version:** (e.g., `DroidLink v2.5.0`)
- **Devices & OS Versions:** (e.g., MacBook Pro M3 macOS 15.2 + Pixel 8 Android 15)
- **Transport Mode:** Wi-Fi LAN (`47921`/`47922`), USB ADB (`47931`/`47932`), or Web Companion (`47980`)
- **Steps to Reproduce** and relevant logs (`adb logcat` or macOS Console).
