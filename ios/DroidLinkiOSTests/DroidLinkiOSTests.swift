// Built with DroidLink by Vaibhav Tripathi.

import DroidLinkCore
@testable import DroidLinkiOS
import Foundation
import XCTest

final class DroidLinkiOSTests: XCTestCase {

    // MARK: - Platform Capability Transparency

    func testUnsupportedAndroidOnlyCapabilitiesAreGracefullyDocumented() {
        let profile = PlatformCapabilityProfile.iosDefault
        XCTAssertEqual(profile.platform, .ios)
        XCTAssertGreaterThanOrEqual(profile.unsupportedFeatures.count, 3)

        let unsupportedCaps = Set(profile.unsupportedFeatures.map(\.capability))
        XCTAssertTrue(unsupportedCaps.contains(DroidLinkCapabilities.notifications))
        XCTAssertTrue(unsupportedCaps.contains(DroidLinkCapabilities.dndBidirectionalV2))
        XCTAssertTrue(unsupportedCaps.contains(DroidLinkCapabilities.sms))

        for feature in profile.unsupportedFeatures {
            XCTAssertFalse(feature.title.isEmpty)
            XCTAssertFalse(feature.reason.isEmpty)
            XCTAssertFalse(profile.supports(feature.capability))
        }
    }

    // MARK: - Scheduled Photo Backup Policy & Incremental Manifest

    func testPhotoBackupOvernightAndDaytimeWindowsAndGuards() {
        let overnightConfig = ScheduledBackupConfigPayload(
            enabled: true,
            windowStartHour: 23,
            windowStartMinute: 0,
            windowEndHour: 6,
            windowEndMinute: 0,
            wifiOnly: true,
            requiresCharging: true,
            includePhotos: true,
            includeFolders: false
        )

        XCTAssertTrue(PhotoBackupPolicy.isWithinBackupWindow(config: overnightConfig, hour: 23, minute: 30))
        XCTAssertTrue(PhotoBackupPolicy.isWithinBackupWindow(config: overnightConfig, hour: 2, minute: 15))
        XCTAssertFalse(PhotoBackupPolicy.isWithinBackupWindow(config: overnightConfig, hour: 6, minute: 0))
        XCTAssertFalse(PhotoBackupPolicy.isWithinBackupWindow(config: overnightConfig, hour: 14, minute: 0))

        // Must require Wi-Fi and charging
        XCTAssertTrue(PhotoBackupPolicy.isEligibleToRun(config: overnightConfig, isOnWifi: true, isCharging: true, hour: 1, minute: 0))
        XCTAssertFalse(PhotoBackupPolicy.isEligibleToRun(config: overnightConfig, isOnWifi: false, isCharging: true, hour: 1, minute: 0))
        XCTAssertFalse(PhotoBackupPolicy.isEligibleToRun(config: overnightConfig, isOnWifi: true, isCharging: false, hour: 1, minute: 0))
        XCTAssertFalse(PhotoBackupPolicy.isEligibleToRun(config: overnightConfig, isOnWifi: true, isCharging: true, hour: 12, minute: 0))

        // Manual run bypasses time window while respecting Wi-Fi/charging toggles
        XCTAssertTrue(PhotoBackupPolicy.isEligibleToRun(config: overnightConfig, isOnWifi: true, isCharging: true, hour: 12, minute: 0, ignoreWindowForManualRun: true))

        // Daytime window
        let daytimeConfig = ScheduledBackupConfigPayload(
            enabled: true,
            windowStartHour: 9,
            windowStartMinute: 0,
            windowEndHour: 17,
            windowEndMinute: 30,
            wifiOnly: true,
            requiresCharging: false,
            includePhotos: true,
            includeFolders: false
        )
        XCTAssertTrue(PhotoBackupPolicy.isWithinBackupWindow(config: daytimeConfig, hour: 10, minute: 0))
        XCTAssertFalse(PhotoBackupPolicy.isWithinBackupWindow(config: daytimeConfig, hour: 18, minute: 0))
    }

    func testPhotoBackupRelativePathAndIncrementalDeduplication() {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 4
        comps.day = 9
        comps.hour = 12
        let date = Calendar(identifier: .gregorian).date(from: comps) ?? Date()

        let rel = PhotoBackupPolicy.relativePhotoPath(fileName: "../IMG_4092.HEIC", creationDate: date)
        XCTAssertTrue(rel.hasPrefix("2026/04/"))
        XCTAssertFalse(rel.contains(".."))

        let manifest = [
            BackupManifestEntryPayload(
                mediaKey: "asset-1",
                fileName: "IMG_0001.JPG",
                relativePath: "2026/04/IMG_0001.JPG",
                sha256: String(repeating: "ab", count: 32),
                sizeBytes: 123_456,
                modifiedMs: 1_000,
                backedUpAtMs: 2_000
            )
        ]
        let remaining = PhotoBackupPolicy.filterNewMediaKeys(
            candidateKeys: ["asset-1", "asset-2", "asset-3"],
            existingManifest: manifest
        )
        XCTAssertEqual(remaining, ["asset-2", "asset-3"])
    }

    // MARK: - VideoToolbox H.264 AVCC -> Annex-B Converter

    func testH264AVCCToAnnexBWithParameterSetsAndMultipleNALUs() {
        let sps = Data([0x67, 0x42, 0xE0, 0x1E])
        let pps = Data([0x68, 0xCE, 0x38, 0x80])
        let idr = Data([0x65, 0x88, 0x84, 0x21, 0x43])
        let slice = Data([0x41, 0x9A, 0x01])

        var avcc = Data()
        var len1 = UInt32(idr.count).bigEndian
        withUnsafeBytes(of: &len1) { avcc.append(contentsOf: $0) }
        avcc.append(idr)
        var len2 = UInt32(slice.count).bigEndian
        withUnsafeBytes(of: &len2) { avcc.append(contentsOf: $0) }
        avcc.append(slice)

        let annexB = H264AnnexBConverter.convertAVCCToAnnexB(avccData: avcc, parameterSets: [sps, pps])

        var expected = Data()
        expected.append(H264AnnexBConverter.startCode)
        expected.append(sps)
        expected.append(H264AnnexBConverter.startCode)
        expected.append(pps)
        expected.append(H264AnnexBConverter.startCode)
        expected.append(idr)
        expected.append(H264AnnexBConverter.startCode)
        expected.append(slice)

        XCTAssertEqual(annexB, expected)
    }

    // MARK: - Wireless Trackpad Acceleration Curve

    func testTrackpadGestureAccelerationScalesWithVelocityAndClampsSensitivity() {
        let slow = TrackpadGestureMath.applyAcceleration(dx: 2.0, dy: 0.0, sensitivity: 1.0)
        let fast = TrackpadGestureMath.applyAcceleration(dx: 40.0, dy: 0.0, sensitivity: 1.0)

        XCTAssertEqual(slow.dx, 2.0 * 0.85, accuracy: 0.001)
        XCTAssertEqual(fast.dx, 40.0 * 1.65, accuracy: 0.001)

        // Sensitivity clamped to [0.4, 3.0]
        let clampedLow = TrackpadGestureMath.applyAcceleration(dx: 10.0, dy: 0.0, sensitivity: 0.05)
        let clampedHigh = TrackpadGestureMath.applyAcceleration(dx: 10.0, dy: 0.0, sensitivity: 99.0)
        XCTAssertEqual(clampedLow.dx, 10.0 * 0.4 * 1.15, accuracy: 0.001)
        XCTAssertEqual(clampedHigh.dx, 10.0 * 3.0 * 1.15, accuracy: 0.001)
    }

    // MARK: - Universal Clipboard Loop Prevention & Pinned Snippet LWW Merge

    func testClipboardLoopGuardAndPinnedSnippetLWWMerge() {
        let logic = ClipboardSyncLogic()
        XCTAssertTrue(logic.shouldPushLocalText("First copy"))
        XCTAssertFalse(logic.shouldPushLocalText("First copy"))

        logic.recordRemoteTextApplied("From Mac")
        XCTAssertFalse(logic.shouldPushLocalText("From Mac"))
        XCTAssertTrue(logic.shouldPushLocalText("New iPhone copy"))

        let local = [
            PinnedSnippetItem(snippetId: "s1", title: "Address", text: "Old Street", updatedAtMs: 1000, isDeleted: false),
            PinnedSnippetItem(snippetId: "s2", title: "Token", text: "ABC", updatedAtMs: 1500, isDeleted: false)
        ]
        let incoming = [
            PinnedSnippetItem(snippetId: "s1", title: "Address", text: "New Ave", updatedAtMs: 2000, isDeleted: false),
            PinnedSnippetItem(snippetId: "s2", title: "Token", text: "ABC", updatedAtMs: 1500, isDeleted: true)
        ]
        let merged = ClipboardSyncLogic.mergePinnedSnippets(local: local, incoming: incoming)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.snippetId, "s1")
        XCTAssertEqual(merged.first?.text, "New Ave")
    }

    // MARK: - Low-Battery Single-Alert Cycle Guard

    func testLowBatteryAlertGuardFiresOncePerDischargeCycle() {
        let guardEngine = LowBatteryAlertGuard()

        XCTAssertNil(guardEngine.evaluate(levelPercent: 50, isCharging: false, thresholdPercent: 15))

        let firstAlert = guardEngine.evaluate(levelPercent: 14, isCharging: false, thresholdPercent: 15)
        XCTAssertNotNil(firstAlert)
        XCTAssertEqual(firstAlert?.levelPercent, 14)

        // Subsequent drops in the same cycle must not spam
        XCTAssertNil(guardEngine.evaluate(levelPercent: 10, isCharging: false, thresholdPercent: 15))

        // Charging resets the cycle
        XCTAssertNil(guardEngine.evaluate(levelPercent: 12, isCharging: true, thresholdPercent: 15))

        let secondCycleAlert = guardEngine.evaluate(levelPercent: 12, isCharging: false, thresholdPercent: 15)
        XCTAssertNotNil(secondCycleAlert)
        XCTAssertNotEqual(firstAlert?.cycleId, secondCycleAlert?.cycleId)
    }
}
