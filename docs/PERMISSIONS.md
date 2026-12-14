# DroidLink Permissions & Privacy Matrix

DroidLink follows a **strict least-privilege** permission model across **macOS**, **Android**, and **iOS**. Every permission maps directly to an explicit user-facing feature, runs **100% locally** over your LAN or USB cable, and degrades gracefully if declined.

---

## 1. Android Permissions (`android/app/src/main/AndroidManifest.xml`)

| Permission / Access | Type | Required Feature(s) | Graceful Fallback When Denied |
|---|---|---|---|
| `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`, `CHANGE_WIFI_STATE`, `CHANGE_WIFI_MULTICAST_STATE` | Install-time (Normal) | Local LAN mTLS (`47921`/`47922`), NSD/mDNS (`_droidlink._tcp`), UDP discovery (`47923`) | Always granted at install; USB ADB loopback (`127.0.0.1:47931`/`47932`) works even with Wi-Fi disabled |
| `NEARBY_WIFI_DEVICES` (`neverForLocation`) | Runtime (Android 13+) | Zero-location local Wi-Fi peer discovery | Falls back to manual IP/QR pairing or USB ADB tunnel |
| `BLUETOOTH_SCAN` (`neverForLocation`), `BLUETOOTH_ADVERTISE`, `BLUETOOTH_CONNECT` | Runtime (Android 12+) | BLE Proximity **"Chipkao-Transfer"** (#2) & **Auto-Lock / Biometric Auto-Unlock** (#15) without requesting GPS/location | BLE proximity banners and Auto-Lock/Unlock pause cleanly; Wi-Fi & USB file transfers work normally |
| `POST_NOTIFICATIONS` | Runtime (Android 13+) | Foreground connection status, parallel transfer speed/ETA progress, incoming Mac alerts | Core tunnel continues running; transfer progress remains visible inside the app & Glance widget |
| `FOREGROUND_SERVICE` (`connectedDevice`, `dataSync`, `camera`, `microphone`, `mediaPlayback`) | Install-time (Declared) | Keeps persistent mTLS connection, parallel chunk transfers, Virtual Cam/Mic, and reverse audio alive in background | System-managed; only active while the corresponding user-initiated session is running |
| `CAMERA` | Runtime | Fast CameraX + ML Kit `dl2://` QR pairing, **Virtual Webcam** (#1), Find My Phone LED torch strobe | Users can pair via Bonjour 6-digit SAS instead of QR; Virtual Webcam disabled with inline rationale |
| `RECORD_AUDIO`, `MODIFY_AUDIO_SETTINGS` | Runtime | **Native Virtual Mic** (#10) 48 kHz PCM streaming to Mac | Virtual Mic toggle disabled; Virtual Webcam can still stream video-only |
| `BIND_NOTIFICATION_LISTENER_SERVICE` *(Special Access)* | System Settings | Live Notification Mirroring, **Per-App Notification Filter** (#4), **Inline Actions** (Reply / Mark as Read / Archive) (#14), Media Session metadata | Notification mirroring disabled; all other continuity features remain fully operational |
| `ACCESS_NOTIFICATION_POLICY` *(Special Access)* | System Settings | **Bidirectional Focus ↔ Do Not Disturb Sync** (#8) | Mac Focus badge remains visible as read-only status; Android DND is not modified |
| `READ_PHONE_STATE`, `CALL_PHONE`, `ANSWER_PHONE_CALLS`, `READ_CALL_LOG` | Runtime | **Mac Dialer & Synced Call Log** (#5), incoming call alerts & Answer/Decline from Mac | Call log tab and remote dialing disabled cleanly; no background telephony access occurs |
| `READ_SMS`, `SEND_SMS`, `RECEIVE_SMS`, `READ_CONTACTS` | Runtime | Synced SMS/MMS threads & contact name resolution on Mac | SMS view disabled; notification-based inline replies still work for messaging apps |
| `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_MEDIA_AUDIO` *(or `READ_EXTERNAL_STORAGE` ≤ API 32)* | Runtime | **Live Screenshot Auto-Push** (#16) & **Scheduled Nighttime Auto Photo Backup** (#19) | Manual file sending still works via zero-permission Android Photo Picker / SAF (`ACTION_OPEN_DOCUMENT`) |
| `USE_BIOMETRIC` | Install-time (Hardware gated) | **Biometric-Gated BLE Auto-Unlock** (#15) signing single-use Mac unlock nonces | Auto-Unlock refuses to approve requests; Walk-Away Auto-Lock can still operate independently |
| `USE_FULL_SCREEN_INTENT`, `VIBRATE`, `WAKE_LOCK` | Install-time / Special (API 34+) | **Find My Phone** full-screen lockscreen alarm & chime override | Falls back to high-priority notification alert |
| `RECEIVE_BOOT_COMPLETED`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | Optional | Auto-reconnect on boot & reliable background BLE/mTLS continuity | User opens DroidLink manually to reconnect; scheduled backups still run via `WorkManager` |
| `<queries>` (`ACTION_MAIN` + `CATEGORY_LAUNCHER`) | Manifest Query | Populates user-installed launcher apps in **Per-App Notification Filter** (#4) without `QUERY_ALL_PACKAGES` | Strictly Play-compliant; only shows standard launchable apps |

> **Android 13+ Sideloaded APK Tip:** If Android greys out **Notification Access** for a sideloaded APK, open **Settings → Apps → DroidLink → ⋮ (top right) → Allow restricted settings**, authenticate, and then enable Notification Access.

---

## 2. macOS Permissions (`macos/Resources/Info.plist` & System Settings)

| Permission / Capability | macOS System Settings Path | Required Feature(s) | Graceful Fallback When Denied |
|---|---|---|---|
| **Local Network** (`NSLocalNetworkUsageDescription`) | Privacy & Security → Local Network | Bonjour (`_droidlink._tcp`), mTLS Wi-Fi control (`47921`) & data (`47922`), Web Companion (`47980`) | Falls back to USB-C `adb forward` (`127.0.0.1:47931`/`47932`) |
| **Bluetooth** (`NSBluetoothAlwaysUsageDescription`) | Privacy & Security → Bluetooth | BLE Proximity **"Chipkao-Transfer"** (#2) & **Auto-Lock / Biometric Auto-Unlock** (#15) | Proximity radar and Auto-Lock/Unlock disable cleanly; Wi-Fi & USB continuity unaffected |
| **Camera System Extension** (`NSSystemExtensionUsageDescription`) | General → Login Items & Extensions → Camera Extensions | **Native macOS Virtual Webcam** (`com.droidlink.macos.camera-extension`) (#1) in Zoom, Meet, Teams & OBS | Live video feed still renders inside DroidLink's built-in preview window |
| **CoreAudio HAL Virtual Mic Driver** (`/Library/Audio/Plug-Ins/HAL/DroidLinkAudio.driver`) | Admin install prompt + `coreaudiod` reload | **Native Virtual Mic** (`DroidLink Virtual Mic`) (#10) with zero third-party drivers | Audio stream remains playable/monitorable locally without system-wide mic routing |
| **Screen & System Audio Recording** (`NSScreenCaptureUsageDescription`) | Privacy & Security → Screen & System Audio Recording | **Reverse Audio Streaming** (#9) using `ScreenCaptureKit` audio-only capture (no screen pixels transmitted) | Reverse audio toggle shows an inline prompt to grant System Audio capture; other audio features unaffected |
| **Accessibility** (`AXIsProcessTrusted`) | Privacy & Security → Accessibility | **Wireless Trackpad & Keyboard** (#6) `CGEvent` cursor/scroll/shortcut injection & Slide Remote keystrokes | Trackpad/keyboard inputs are ignored safely until Accessibility is enabled |
| **Automation / Apple Events** (`NSAppleEventsUsageDescription`) | Privacy & Security → Automation | Keynote/PowerPoint Presentation Remote, macOS **Focus ↔ DND Sync** (#8) Shortcuts trigger, authorized HAL driver install | Manual Focus toggle and standard media keys still work |
| **Notifications** (`UNUserNotificationCenter`) | Notifications → DroidLink | Mirrored Android notifications, **Inline Actions** (#14), **Battery <15% Alert** (#11), **Screenshot Auto-Push** (#16) | Alerts remain visible inside the DroidLink Dashboard & Menu Bar popover |
| **Camera & Microphone** (`NSCameraUsageDescription`, `NSMicrophoneUsageDescription`) | Privacy & Security → Camera / Microphone | Local A/V bridge verification & hardware device enumeration | Bridge runs in receive-only / preview mode where permitted |
| **macOS Keychain** (`kSecClassKey` / `kSecClassGenericPassword`) | Automatic (User Login Keychain) | ECDSA P-256 identity, Multi-Mac pinned X.509 certificates, rotating BLE secrets | Required for encrypted mTLS pairing |

---

## 3. iOS Permissions (`ios/DroidLinkiOS/Info.plist`)

| Permission / Capability | Usage Key | Required Feature(s) | Graceful Fallback When Denied |
|---|---|---|---|
| **Local Network & Bonjour** | `NSLocalNetworkUsageDescription`, `NSBonjourServices` (`_droidlink._tcp`) | Discovering and connecting to paired Macs (`Home Mac`, `Office Mac`) over mTLS Wi-Fi | Prompts user to enable Local Network in iOS Settings |
| **Bluetooth** | `NSBluetoothAlwaysUsageDescription` | BLE Proximity **"Chipkao-Transfer"** (#2) live distance indicator & near-field tap-to-send | Manual file/clipboard/trackpad features continue over Wi-Fi mTLS |
| **Camera** | `NSCameraUsageDescription` | Fast `dl2://` QR pairing & streaming H.264 video to macOS **Virtual Webcam** (#1) | Pair via 6-digit Bonjour SAS code instead of QR; webcam tab disabled cleanly |
| **Microphone** | `NSMicrophoneUsageDescription` | Optional 48 kHz voice audio to macOS **Virtual Mic** (#10) | Webcam streams video-only |
| **Photo Library (Read & Add)** | `NSPhotoLibraryUsageDescription`, `NSPhotoLibraryAddUsageDescription` | **Scheduled Nighttime Auto Photo Backup** (#19) & saving media received from Mac | Single-item sharing still works via iOS system `PhotosPicker` and **Share Extension** (`DroidLinkiOSShareExtension`) |
| **Background Tasks & Modes** | `BGTaskSchedulerPermittedIdentifiers` (`com.droidlink.ios.photo-backup`), `UIBackgroundModes` | Incremental Wi-Fi + Charging nighttime backups & BLE proximity continuity | Backups run on-demand when opening the app |

> **Honest iOS Platform Boundaries:** Because iOS sandboxes system telephony, SMS databases, global notification interception, and OS-level DND mutation, DroidLink for iOS intentionally omits Android-only SMS/Call/Notification Listener hooks and focuses cleanly on mTLS Multi-Mac continuity, 6-stream parallel transfers, Share Extension spooling, Wireless Trackpad, Virtual Webcam/Mic, Universal Clipboard, Shared Quick Notes, Find My Mac, BLE Proximity, and Scheduled Photo Backup.
