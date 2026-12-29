package com.droidlink.app.protocol

import androidx.annotation.Keep
import kotlinx.serialization.Serializable
import java.util.UUID

// ============================================================================
// DroidLink v3.1.0 — Protocol V2/V3 Typed Wire Payloads (R8-safe @Keep)
// Mirrors Batch 1 `DroidLinkCore/Protocol/ProtocolV3Payloads.swift` &
// `protocol/protocol-spec-v2.json` byte-for-byte.
// ============================================================================

// MARK: - Virtual File System (VFS) Payloads

@Keep
@Serializable
data class VfsEntryItem(
    val name: String,
    val path: String,
    val isDirectory: Boolean,
    val sizeBytes: Long,
    val modifiedMs: Long,
    val mimeType: String? = null,
    val isReadable: Boolean = true,
    val isWritable: Boolean = true,
    val sha256: String? = null
)

@Keep
@Serializable
data class FsListPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val path: String,
    val includeHidden: Boolean = false,
    val cursor: String? = null,
    val limit: Int = 200
)

@Keep
@Serializable
data class FsListResponsePayload(
    val requestId: String,
    val path: String,
    val entries: List<VfsEntryItem>,
    val nextCursor: String? = null,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class FsStatPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val path: String,
    val computeSha256: Boolean = false
)

@Keep
@Serializable
data class FsStatResponsePayload(
    val requestId: String,
    val exists: Boolean,
    val entry: VfsEntryItem? = null,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class FsThumbnailPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val path: String,
    val maxWidth: Int = 256,
    val maxHeight: Int = 256,
    val quality: Int = 75
)

@Keep
@Serializable
data class FsThumbnailResponsePayload(
    val requestId: String,
    val path: String,
    val mimeType: String = "image/jpeg",
    val width: Int = 0,
    val height: Int = 0,
    val thumbnailBase64: String? = null,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class FsMkdirPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val path: String,
    val createIntermediates: Boolean = true
)

@Keep
@Serializable
data class FsRenamePayload(
    val requestId: String = UUID.randomUUID().toString(),
    val sourcePath: String,
    val destinationPath: String,
    val overwrite: Boolean = false
)

@Keep
@Serializable
data class FsDeletePayload(
    val requestId: String = UUID.randomUUID().toString(),
    val path: String,
    val recursive: Boolean = false,
    val moveToTrash: Boolean = true
)

@Keep
@Serializable
data class FsOpResultPayload(
    val requestId: String,
    val operation: String,
    val success: Boolean,
    val resultingPath: String? = null,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class FsRangePullPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val path: String,
    val offsetBytes: Long,
    val lengthBytes: Int
)

@Keep
@Serializable
data class FsRangePullResponsePayload(
    val requestId: String,
    val path: String,
    val offsetBytes: Long,
    val totalBytes: Long,
    val dataBase64: String,
    val chunkSha256: String,
    val eof: Boolean,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class FsRangePushPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val path: String,
    val offsetBytes: Long,
    val totalBytes: Long,
    val dataBase64: String,
    val chunkSha256: String,
    val truncate: Boolean = false,
    val commit: Boolean = false
)

@Keep
@Serializable
data class FsRangePushAckPayload(
    val requestId: String,
    val path: String,
    val acceptedOffsetBytes: Long,
    val bytesWritten: Int,
    val verifiedSha256: String? = null,
    val success: Boolean,
    val errorMessage: String? = null
)

// MARK: - Delta Sync Payloads

@Keep
@Serializable
data class DeltaBlockSigWireItem(
    val blockIndex: Int,
    val offsetBytes: Long,
    val lengthBytes: Int,
    val weakRollingHash: Long,
    val strongSha256: String
)

@Keep
@Serializable
data class DeltaSigPayload(
    val syncRootId: String,
    val relativePath: String,
    val blockSizeBytes: Int,
    val totalBytes: Long,
    val fileSha256: String,
    val modifiedMs: Long,
    val revisionId: String,
    val blocks: List<DeltaBlockSigWireItem>
)

@Keep
@Serializable
data class DeltaPatchWireOp(
    val kind: String, // "copy" | "literal"
    val blockIndex: Int? = null,
    val offsetBytes: Long? = null,
    val lengthBytes: Int,
    val dataBase64: String? = null
)

@Keep
@Serializable
data class DeltaPatchPayload(
    val syncRootId: String,
    val relativePath: String,
    val baseFileSha256: String,
    val targetFileSha256: String,
    val baseRevisionId: String,
    val targetRevisionId: String,
    val blockSizeBytes: Int,
    val targetTotalBytes: Long,
    val operations: List<DeltaPatchWireOp>,
    val savedBytes: Long,
    val literalBytes: Long
)

@Keep
@Serializable
data class DeltaPatchAckPayload(
    val syncRootId: String,
    val relativePath: String,
    val appliedRevisionId: String,
    val verifiedSha256: String,
    val success: Boolean,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class DeltaConflictPayload(
    val syncRootId: String,
    val relativePath: String,
    val commonAncestorSha256: String? = null,
    val localSha256: String,
    val remoteSha256: String,
    val localModifiedMs: Long,
    val remoteModifiedMs: Long,
    val localDeviceId: String,
    val remoteDeviceId: String,
    val resolution: String,
    val conflictCopyPath: String? = null
)

// MARK: - Camera Roll Lazy Preview Payloads

@Keep
@Serializable
data class CameraRollMediaItem(
    val mediaId: String,
    val fileName: String,
    val mimeType: String,
    val sizeBytes: Long,
    val width: Int,
    val height: Int,
    val durationMs: Long? = null,
    val takenAtMs: Long,
    val bucketName: String = "Camera"
)

@Keep
@Serializable
data class CameraRollListPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val bucketId: String? = null,
    val cursor: String? = null,
    val limit: Int = 60,
    val includeVideos: Boolean = true
)

@Keep
@Serializable
data class CameraRollListResponsePayload(
    val requestId: String,
    val items: List<CameraRollMediaItem>,
    val nextCursor: String? = null
)

@Keep
@Serializable
data class CameraRollThumbPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val mediaIds: List<String>,
    val maxDimensionPx: Int = 240,
    val quality: Int = 72
)

@Keep
@Serializable
data class CameraRollThumbItem(
    val mediaId: String,
    val mimeType: String = "image/jpeg",
    val width: Int,
    val height: Int,
    val thumbnailBase64: String
)

@Keep
@Serializable
data class CameraRollThumbResponsePayload(
    val requestId: String,
    val thumbnails: List<CameraRollThumbItem>
)

@Keep
@Serializable
data class CameraRollFetchPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val mediaId: String,
    val originalQuality: Boolean = true,
    val preferredTransferPort: Int? = null
)

@Keep
@Serializable
data class CameraRollFetchResponsePayload(
    val requestId: String,
    val mediaId: String,
    val transferId: String? = null,
    val fileName: String,
    val mimeType: String,
    val sizeBytes: Long,
    val sha256: String? = null,
    val accepted: Boolean,
    val errorMessage: String? = null
)

// MARK: - Outbound Quick Share & APK Install Payloads

@Keep
@Serializable
data class QuickShareSendPayload(
    val shareId: String = UUID.randomUUID().toString(),
    val targetNearbyName: String? = null,
    val fileNames: List<String>,
    val mimeTypes: List<String>,
    val totalBytes: Long,
    val transferIds: List<String>
)

@Keep
@Serializable
data class QuickShareStatusPayload(
    val shareId: String,
    val state: String,
    val targetNearbyName: String? = null,
    val progressFraction: Double = 0.0,
    val message: String? = null
)

@Keep
@Serializable
data class ApkInstallRequestPayload(
    val installId: String = UUID.randomUUID().toString(),
    val transferId: String,
    val fileName: String,
    val packageName: String? = null,
    val sha256: String,
    val sizeBytes: Long,
    val allowDowngrade: Boolean = false
)

@Keep
@Serializable
data class ApkInstallStatusPayload(
    val installId: String,
    val packageName: String? = null,
    val state: String,
    val errorMessage: String? = null
)

// MARK: - Universal Control & Extended Display Payloads

@Keep
@Serializable
data class UcEdgeEnterPayload(
    val sessionId: String,
    val edge: String, // "left" | "right" | "top" | "bottom"
    val normPosition: Double,
    val sourcePlatform: String,
    val targetDeviceId: String,
    val cursorSpeedScale: Double = 1.0
)

@Keep
@Serializable
data class UcInputPayload(
    val sessionId: String,
    val seq: Long,
    val eventKind: String,
    val dx: Double = 0.0,
    val dy: Double = 0.0,
    val button: Int? = null,
    val keyCode: Int? = null,
    val modifiersMask: Long = 0L,
    val text: String? = null
)

@Keep
@Serializable
data class UcEdgeExitPayload(
    val sessionId: String,
    val edge: String,
    val normPosition: Double,
    val reason: String? = null
)

@Keep
@Serializable
data class UcStatePayload(
    val sessionId: String,
    val active: Boolean,
    val focusedDeviceId: String,
    val arrangedEdge: String
)

@Keep
@Serializable
data class ExtDisplayConfigPayload(
    val sessionId: String,
    val enabled: Boolean,
    val width: Int = 1920,
    val height: Int = 1080,
    val scaleFactor: Double = 2.0,
    val fps: Int = 60,
    val bitrateBps: Int = 12_000_000,
    val streamPort: Int = DroidLinkPorts.EXTENDED_DISPLAY_STREAM_PORT,
    val arrangementEdge: String = "right",
    val codec: String = "h264"
)

@Keep
@Serializable
data class ExtDisplayStatusPayload(
    val sessionId: String,
    val active: Boolean,
    val actualWidth: Int = 0,
    val actualHeight: Int = 0,
    val actualFps: Double = 0.0,
    val bitrateBps: Int = 0,
    val latencyMs: Double = 0.0,
    val message: String? = null
)

@Keep
@Serializable
data class ExtDisplayTouchPayload(
    val sessionId: String,
    val action: String,
    val pointerId: Int = 0,
    val normX: Double,
    val normY: Double,
    val pressure: Double = 1.0,
    val deltaX: Double = 0.0,
    val deltaY: Double = 0.0,
    val scale: Double = 1.0,
    val tiltX: Double = 0.0,
    val tiltY: Double = 0.0,
    val toolType: String = "finger"
)

// MARK: - BLE Instant Hotspot, Document Scanner & PDF Markup Payloads

@Keep
@Serializable
data class HotspotRequestPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val action: String,
    val prefer5Ghz: Boolean = true,
    val bleEphemeralTokenHex: String? = null
)

@Keep
@Serializable
data class HotspotStatusPayload(
    val requestId: String,
    val enabled: Boolean,
    val ssid: String? = null,
    val passphrase: String? = null,
    val band: String? = null,
    val batteryPercent: Int? = null,
    val cellularSignalBars: Int? = null,
    val requiresUserPrompt: Boolean = false,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class DocScanRequestPayload(
    val scanId: String = UUID.randomUUID().toString(),
    val outputFormat: String = "pdf",
    val autoCrop: Boolean = true,
    val enhanceContrast: Boolean = true,
    val runOcr: Boolean = true,
    val maxPages: Int = 20
)

@Keep
@Serializable
data class DocScanResultPayload(
    val scanId: String,
    val pageCount: Int,
    val fileName: String,
    val mimeType: String = "application/pdf",
    val sizeBytes: Long,
    val sha256: String,
    val transferId: String? = null,
    val extractedText: String? = null,
    val success: Boolean = true,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class PdfMarkupAnnotationItem(
    val annotationId: String = UUID.randomUUID().toString(),
    val kind: String,
    val colorHex: String = "#FFCC00",
    val strokeWidth: Double = 2.0,
    val normPoints: List<Double> = emptyList(),
    val text: String? = null,
    val updatedAtMs: Long = System.currentTimeMillis(),
    val isDeleted: Boolean = false
)

@Keep
@Serializable
data class PdfMarkupSyncPayload(
    val documentId: String,
    val fileSha256: String,
    val pageIndex: Int,
    val annotations: List<PdfMarkupAnnotationItem>
)

// MARK: - Biometric sudo/SSH Challenge-Response & Single-App Mirror Payloads

@Keep
@Serializable
data class BioAuthChallengePayload(
    val challengeId: String = UUID.randomUUID().toString(),
    val kind: String,
    val promptTitle: String,
    val commandSummary: String,
    val hostName: String,
    val userName: String,
    val nonceBase64URL: String,
    val expiresAtMs: Long
)

@Keep
@Serializable
data class BioAuthResponsePayload(
    val challengeId: String,
    val approved: Boolean,
    val signatureBase64URL: String? = null,
    val publicKeyFingerprint: String? = null,
    val biometricMethod: String = "none",
    val reason: String? = null
)

@Keep
@Serializable
data class SingleAppMirrorLaunchPayload(
    val sessionId: String = UUID.randomUUID().toString(),
    val packageName: String,
    val activityName: String? = null,
    val virtualDisplayWidth: Int = 1080,
    val virtualDisplayHeight: Int = 2160,
    val densityDpi: Int = 420,
    val fps: Int = 60,
    val bitrateBps: Int = 8_000_000,
    val streamPort: Int = DroidLinkPorts.MIRROR_STREAM_PORT
)

@Keep
@Serializable
data class SingleAppMirrorStatusPayload(
    val sessionId: String,
    val packageName: String,
    val active: Boolean,
    val virtualDisplayId: Int? = null,
    val width: Int = 0,
    val height: Int = 0,
    val fallbackFullScreen: Boolean = false,
    val errorMessage: String? = null
)

// MARK: - On-Device OCR, Live Webcam Controls & Voice Dictation Payloads

@Keep
@Serializable
data class OcrRequestPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val sourceKind: String,
    val imageBase64: String? = null,
    val transferId: String? = null,
    val languageHints: List<String> = listOf("en")
)

@Keep
@Serializable
data class OcrTextBlockItem(
    val text: String,
    val confidence: Double,
    val normX: Double,
    val normY: Double,
    val normWidth: Double,
    val normHeight: Double
)

@Keep
@Serializable
data class OcrResultPayload(
    val requestId: String,
    val fullText: String,
    val blocks: List<OcrTextBlockItem> = emptyList(),
    val detectedLanguage: String? = null,
    val engine: String = "mlkit",
    val latencyMs: Long = 0L,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class WebcamControlUpdatePayload(
    val sessionId: String,
    val cameraFacing: String? = null,
    val zoomRatio: Double? = null,
    val exposureBias: Double? = null,
    val torchEnabled: Boolean? = null,
    val autoFraming: Boolean? = null,
    val portraitBlur: Boolean? = null,
    val studioLight: Boolean? = null,
    val micGainDb: Double? = null,
    val noiseSuppression: Boolean? = null
)

@Keep
@Serializable
data class WebcamControlStatePayload(
    val sessionId: String,
    val cameraFacing: String = "back",
    val zoomRatio: Double = 1.0,
    val minZoomRatio: Double = 1.0,
    val maxZoomRatio: Double = 5.0,
    val exposureBias: Double = 0.0,
    val torchEnabled: Boolean = false,
    val autoFraming: Boolean = false,
    val portraitBlur: Boolean = false,
    val studioLight: Boolean = false,
    val micGainDb: Double = 0.0,
    val noiseSuppression: Boolean = true
)

@Keep
@Serializable
data class VoiceDictationStartPayload(
    val sessionId: String = UUID.randomUUID().toString(),
    val locale: String = "en-US",
    val autoPunctuate: Boolean = true,
    val insertMode: String = "type_active_field"
)

@Keep
@Serializable
data class VoiceDictationChunkPayload(
    val sessionId: String,
    val seq: Int,
    val text: String,
    val isFinal: Boolean,
    val confidence: Double? = null,
    val locale: String = "en-US"
)

@Keep
@Serializable
data class VoiceDictationStopPayload(
    val sessionId: String,
    val finalText: String? = null,
    val reason: String? = null
)

// MARK: - Smart OTP Auto-Fill, Browser Tab Handoff, Macro Deck & Privacy Blackout

@Keep
@Serializable
data class OtpAutofillRequestPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val domain: String? = null,
    val appName: String? = null,
    val maxAgeSeconds: Int = 120
)

@Keep
@Serializable
data class OtpAutofillResultPayload(
    val requestId: String,
    val otpId: String,
    val code: String,
    val sender: String,
    val domainHint: String? = null,
    val autoTyped: Boolean = false,
    val expiresAtMs: Long,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class BrowserTabHandoffPayload(
    val handoffId: String = UUID.randomUUID().toString(),
    val url: String,
    val title: String,
    val browserName: String,
    val scrollFraction: Double? = null,
    val faviconBase64: String? = null,
    val sourcePlatform: String,
    val openImmediately: Boolean = true
)

@Keep
@Serializable
data class BrowserTabAckPayload(
    val handoffId: String,
    val opened: Boolean,
    val targetBrowser: String? = null,
    val errorMessage: String? = null
)

@Keep
@Serializable
data class MacroDeckButtonItem(
    val buttonId: String,
    val label: String,
    val iconName: String,
    val accentHex: String? = null,
    val actionKind: String,
    val isToggle: Boolean = false,
    val isActive: Boolean = false,
    val badgeText: String? = null
)

@Keep
@Serializable
data class MacroDeckStatePayload(
    val deckId: String,
    val profileName: String,
    val columns: Int = 4,
    val rows: Int = 3,
    val buttons: List<MacroDeckButtonItem>
)

@Keep
@Serializable
data class MacroDeckTriggerPayload(
    val invocationId: String = UUID.randomUUID().toString(),
    val deckId: String,
    val buttonId: String,
    val pressKind: String = "tap",
    val argument: String? = null
)

@Keep
@Serializable
data class MacroDeckResultPayload(
    val invocationId: String,
    val buttonId: String,
    val success: Boolean,
    val isActive: Boolean? = null,
    val feedbackMessage: String? = null
)

@Keep
@Serializable
data class PrivacyBlackoutSetPayload(
    val enabled: Boolean,
    val dimBrightnessPercent: Int = 0,
    val lockScreenOnExit: Boolean = false,
    val reason: String? = null
)

@Keep
@Serializable
data class PrivacyBlackoutStatusPayload(
    val active: Boolean,
    val previousBrightnessPercent: Int? = null,
    val supported: Boolean = true,
    val message: String? = null
)

// MARK: - Call Audio, Automation Triggers, Diagnostics & Eco Power Payloads

@Keep
@Serializable
data class CallAudioRoutePayload(
    val callId: String,
    val route: String,
    val hostAudioPort: Int? = null,
    val sampleRateHz: Int = 48_000,
    val isActive: Boolean = true
)

@Keep
@Serializable
data class AutomationTriggerPayload(
    val triggerId: String = UUID.randomUUID().toString(),
    val ruleId: String,
    val eventKind: String,
    val parameters: Map<String, String> = emptyMap(),
    val triggeredAtMs: Long = System.currentTimeMillis()
)

@Keep
@Serializable
data class AutomationResultPayload(
    val triggerId: String,
    val ruleId: String,
    val executed: Boolean,
    val message: String? = null
)

@Keep
@Serializable
data class DiagnosticsRequestPayload(
    val requestId: String = UUID.randomUUID().toString(),
    val includeTransportMetrics: Boolean = true,
    val includeRecentLogs: Boolean = false
)

@Keep
@Serializable
data class DiagnosticsReportPayload(
    val requestId: String,
    val appVersion: String = DroidLinkAppMetadata.APP_VERSION,
    val protocolVersion: Int = DroidLinkPorts.PROTOCOL_VERSION,
    val platform: String = "android",
    val transportMode: String,
    val rttMs: Double? = null,
    val packetLossPercent: Double? = null,
    val throughputMbps: Double? = null,
    val ecoPowerState: String = "ACTIVE_SESSION",
    val ecoPowerProfile: String = "Balanced Auto",
    val bleActive: Boolean = false,
    val pendingOfflineQueueCount: Int = 0,
    val uptimeSeconds: Long = 0L,
    val warnings: List<String> = emptyList(),
    val sampledAtMs: Long = System.currentTimeMillis()
)

@Keep
@Serializable
data class EcoPowerConfigPayload(
    val profile: String = "Balanced Auto",
    val autoSleepEnabled: Boolean = true,
    val lowBatteryThresholdPercent: Int = 15
)

@Keep
@Serializable
data class EcoPowerStatusPayload(
    val state: String,
    val profile: String,
    val heartbeatIntervalMs: Int,
    val bleScanIntervalMs: Int,
    val reason: String,
    val updatedAtMs: Long = System.currentTimeMillis()
)

// MARK: - [FEAT-23] Mac Remote Desktop & Headless Mac mini Mode Payloads

@Keep
@Serializable
data class MacRemoteDesktopConfigPayload(
    val sessionId: String = "",
    val enabled: Boolean = false,
    val displayMode: String = "auto",
    val width: Int = 1920,
    val height: Int = 1080,
    val hiDpi: Boolean = true,
    val fps: Int = 60,
    val bitrateBps: Int = 14_000_000,
    val streamPort: Int = DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT,
    val codec: String = "hevc",
    val privacyCurtainEnabled: Boolean = false,
    val reverseAudioRequested: Boolean = false
)

@Keep
@Serializable
data class MacRemoteDesktopStatusPayload(
    val sessionId: String = "",
    val active: Boolean = false,
    val usingVirtualDisplay: Boolean = false,
    val headlessDetected: Boolean = false,
    val physicalDisplayCount: Int = 0,
    val actualWidth: Int = 0,
    val actualHeight: Int = 0,
    val hiDpi: Boolean = true,
    val actualFps: Double = 0.0,
    val bitrateBps: Int = 0,
    val codec: String = "hevc",
    val streamPort: Int = DroidLinkPorts.MAC_REMOTE_DESKTOP_STREAM_PORT,
    val privacyCurtainActive: Boolean = false,
    val powerAssertionActive: Boolean = false,
    val unattendedAllowed: Boolean = false,
    val screenRecordingGranted: Boolean = true,
    val accessibilityGranted: Boolean = true,
    val message: String? = null,
    val fallbackGuidance: String? = null
)

@Keep
@Serializable
data class MacRemoteDesktopInputPayload(
    val sessionId: String = "",
    val seq: Long = 0L,
    val kind: String = "move_rel",
    val dx: Double = 0.0,
    val dy: Double = 0.0,
    val normX: Double = 0.5,
    val normY: Double = 0.5,
    val button: Int = 0,
    val clickCount: Int = 1,
    val isDown: Boolean = false,
    val macKeyCode: Int? = null,
    val modifiersMask: Int = 0,
    val text: String? = null
)

