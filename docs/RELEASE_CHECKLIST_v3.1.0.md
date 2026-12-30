# DroidLink v3.1.0 Release Checklist

> Real-device verification checklist prior to publishing the `v3.1.0` GitHub Release.
> Built with DroidLink by Vaibhav Tripathi.

## 1. Signing & In-Place Upgrade Compatibility

- [ ] Confirm the Android release APK (`versionCode = 310`, `versionName = "3.1.0"`) is signed with the **same release keystore** used for `v3.0.0` so existing installs upgrade in place without uninstalling or losing paired host trust pins.
- [ ] Verify release signing reads strictly from environment / GitHub Actions Secrets (`DROIDLINK_KEYSTORE_PATH`, `DROIDLINK_KEYSTORE_PASSWORD`, `DROIDLINK_KEY_ALIAS`, `DROIDLINK_KEY_PASSWORD`) with zero hardcoded passwords.
- [ ] Confirm macOS `Info.plist`, `Resources/Info.plist`, `ShareExtension-Info.plist`, `DroidLinkCameraExtension-Info.plist`, and `DroidLinkAudioDriver/Info.plist` all report `3.1.0` (`310`).

## 2. GitHub Release Artifacts & Checksums

- [ ] Confirm the GitHub Release for tag `v3.1.0` attaches:
  - Signed Android release `.apk`
  - macOS `.dmg` and/or `.zip` archive
  - `SHA256SUMS.txt` containing matching SHA-256 digests for every attached binary
- [ ] Verify downloaded checksums locally against `SHA256SUMS.txt` before announcing the release.

## 3. Real-Device Smoke Test (M4 MacBook Air / Mac mini + Android)

- [ ] **Pairing & Trust Persistence:** Confirm previously paired devices reconnect over mTLS 1.3 automatically after upgrading from `v3.0.0` → `v3.1.0` with no re-pair prompt.
- [ ] **macOS Permissions:** Verify **Screen Recording** and **Accessibility** permissions remain healthy (or guide cleanly if freshly installed).
- [ ] **`FEAT-23` Mac Remote Desktop & Privacy Curtain:**
  - Open **Mac Remote Desktop** from Android over LAN, USB Direct, and Tailscale/WireGuard.
  - Verify Trackpad and Direct Touch input, L/M/R-Click, Drag Lock, Keyboard, and resolution preset switching.
  - Toggle **Privacy Curtain** on and confirm physical Mac display(s) black out while remote session stays active, then restore cleanly on disconnect.
  - **Headless Mac mini:** Disconnect physical HDMI/DisplayPort display and verify Auto (Headless-Aware) / Virtual Headless mode provisions a usable virtual desktop and releases its power assertion on disconnect.

## 4. `FEAT-24` In-App GitHub Release Notifier & Verified Updater

- [ ] **`lanOnlyStrictMode = true`:** Confirm automatic and manual GitHub Release checks are **paused** with zero outbound HTTPS requests.
- [ ] **`lanOnlyStrictMode = false`:** Confirm update check queries only public GitHub Releases, verifies `SHA256SUMS.txt`, and displays **only the target release's notes** (no cumulative older changelog entries).
- [ ] Confirm missing `SHA256SUMS.txt` triggers the explicit unverified confirmation warning before install.

## 5. Current-Version-Only Post-Update "What's New in v3.1.0"

- [ ] Upgrade from a prior version (or clear `lastSeenWhatsNewVersion` in prefs/defaults) and launch Android and macOS.
- [ ] Confirm **"What's New in v3.1.0"** displays **only** `v3.1.0` highlights — zero `v1.x`, `v2.x`, `v2.5.0`, or `v3.0.0` entries, no older-version tabs, and no "View older updates" links.
- [ ] Dismiss the sheet, relaunch the app, and confirm it does **not** reappear (`lastSeenWhatsNewVersion == "3.1.0"`).
- [ ] Open **"What's New"** from Settings/Sidebar and confirm it opens the exact same current-version-only `v3.1.0` view.
- [ ] Check Obsidian-Slate Dark Mode, Alabaster Light Mode, attribution (`"Built with DroidLink by Vaibhav Tripathi"`), VoiceOver/TalkBack labels, and `>= 48dp` Android touch targets.

## 6. CI Verification Commands

```bash
cd DroidLinkCore && swift test
cd macos && swift test
cd android && ./gradlew :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease --stacktrace
```
