## Summary

<!-- Describe what this pull request changes and why. Link related issues below. -->

Fixes #

## Scope

- [ ] Android (`android/`)
- [ ] macOS Host / Extensions / Audio HAL (`macos/`)
- [ ] iOS Companion & Share Extension (`ios/`)
- [ ] Shared Swift Core (`DroidLinkCore/`)
- [ ] Protocol v2 Spec (`protocol/protocol-spec-v2.json`)
- [ ] Documentation & Assets (`README.md`, `docs/`, `CHANGELOG.md`)

## Verification Checklist

- [ ] Preserves `protocolVersion: 2` backward compatibility and zero-cloud mTLS 1.3 security boundaries
- [ ] Android unit tests & debug APK build pass (`cd android && ./gradlew testDebugUnitTest assembleDebug`)
- [ ] `DroidLinkCore` tests pass (`cd DroidLinkCore && swift test`) *(if Swift files touched)*
- [ ] macOS tests pass (`cd macos && swift test`) *(if macOS files touched)*
- [ ] No hardcoded secrets, API keys, or cloud telemetry introduced
- [ ] Updated `docs/PERMISSIONS.md` / `docs/ARCHITECTURE.md` if permissions or protocol envelopes changed
- [ ] Retained dual-license headers and attribution (`LICENSE` / `THIRD-PARTY-NOTICES.md`)

## Screenshots / Preview

<!-- Attach Dark & Light mode screenshots for UI changes across Android, macOS, or iOS. -->
