package com.droidlink.app.diagnostics

import android.Manifest
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.droidlink.app.mirror.DroidLinkAccessibilityService
import com.droidlink.app.power.EcoPowerState
import com.droidlink.app.protocol.DiagnosticsReportPayload
import com.droidlink.app.protocol.DiagnosticsRequestPayload
import com.droidlink.app.protocol.DroidLinkAppMetadata
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

enum class PermissionSeverity {
    REQUIRED,
    RECOMMENDED,
    OPTIONAL
}

data class PermissionHealthItem(
    val id: String,
    val title: String,
    val description: String,
    val granted: Boolean,
    val severity: PermissionSeverity,
    val settingsAction: String
)

data class PermissionHealthSnapshot(
    val items: List<PermissionHealthItem>,
    val batteryOptimizationIgnored: Boolean,
    val healthyRequiredCount: Int,
    val totalRequiredCount: Int,
    val checkedAtMs: Long = System.currentTimeMillis()
) {
    val allRequiredGranted: Boolean
        get() = healthyRequiredCount == totalRequiredCount
}

data class DiagnosticsTelemetrySnapshot(
    val appVersion: String = DroidLinkAppMetadata.APP_VERSION,
    val protocolVersion: Int = DroidLinkPorts.PROTOCOL_VERSION,
    val transportMode: String = "Disconnected",
    val mtlsVerified: Boolean = false,
    val peerFingerprintPrefix: String = "",
    val rttMs: Double? = null,
    val ecoPowerState: String = EcoPowerState.CONNECTED_IDLE.wireValue,
    val ecoPowerProfile: String = "Balanced Auto",
    val bleActive: Boolean = false,
    val pendingOfflineQueueCount: Int = 0,
    val uptimeSeconds: Long = 0L,
    val warnings: List<String> = emptyList()
)

@Serializable
data class SanitizedDiagnosticBundle(
    val schemaVersion: Int = 1,
    val generatedAtMs: Long,
    val appVersion: String,
    val protocolVersion: Int,
    val androidSdkInt: Int,
    val transportMode: String,
    val mtlsVerified: Boolean,
    val peerFingerprintPrefix: String,
    val rttMs: Double?,
    val ecoPowerState: String,
    val ecoPowerProfile: String,
    val bleActive: Boolean,
    val pendingOfflineQueueCount: Int,
    val uptimeSeconds: Long,
    val batteryOptimizationIgnored: Boolean,
    val grantedPermissions: List<String>,
    val missingPermissions: List<String>,
    val warnings: List<String>,
    val redactedRecentLogs: List<String>
)

/**
 * `[FEAT-17]` Privacy-safe Diagnostic Bundle redactor.
 * Strips bearer/pairing tokens, PEM private keys, 4-8 digit OTP codes, phone numbers,
 * and raw clipboard bodies before exporting local diagnostic bundles.
 */
object DiagnosticBundleRedactor {
    private val PEM_KEY_REGEX = Regex(
        """-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----""",
        RegexOption.IGNORE_CASE
    )
    private val BEARER_REGEX = Regex(
        """(?i)\bBearer\s+[A-Za-z0-9\-._~+/]+=*"""
    )
    private val TOKEN_KV_REGEX = Regex(
        """(?i)(token|secret|password|passphrase|authorization|auth_token|pairing_token|qrtoken|clipboard_text|raw_text)\s*[:=]\s*["']?([^"'\s,;}{]{4,})["']?"""
    )
    private val OTP_REGEX = Regex(
        """(?i)\b(otp|code|passcode|pin)\s*(?:is|:|=)?\s*([0-9]{4,8})\b"""
    )
    private val PHONE_REGEX = Regex("""(?<!\d)(\+?[0-9][0-9\-\s()]{7,14}[0-9])(?!\d)""")
    private val EMAIL_REGEX = Regex("""[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}""")

    fun redact(raw: String): String {
        var out = PEM_KEY_REGEX.replace(raw, "[REDACTED_PRIVATE_KEY]")
        out = BEARER_REGEX.replace(out, "Bearer [REDACTED]")
        out = TOKEN_KV_REGEX.replace(out) { match ->
            "${match.groupValues[1]}=[REDACTED]"
        }
        out = OTP_REGEX.replace(out) { match ->
            "${match.groupValues[1]}=[REDACTED_OTP]"
        }
        out = EMAIL_REGEX.replace(out, "[REDACTED_EMAIL]")
        out = PHONE_REGEX.replace(out, "[REDACTED_PHONE]")
        return out
    }

    fun redactLines(lines: List<String>, maxLines: Int = 150): List<String> =
        lines.takeLast(maxLines).map { redact(it) }
}

/**
 * `[FEAT-17]` Diagnostics, Live Telemetry & Guided Permission/Battery-Optimization Health Engine.
 * - Responds to `DIAGNOSTICS_REQUEST` with live `DIAGNOSTICS_REPORT`.
 * - Audits Android permissions, Notification Listener, Accessibility, DND access, and
 *   `PowerManager.isIgnoringBatteryOptimizations` with direct settings intent actions.
 * - Exports privacy-safe, redacted local JSON Diagnostic Bundles.
 */
class DiagnosticsHealthModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val telemetryProvider: () -> DiagnosticsTelemetrySnapshot,
    private val recentLogsProvider: () -> List<String> = { emptyList() }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val startedAtMs: Long = System.currentTimeMillis()
    private val prettyJson = Json { prettyPrint = true; encodeDefaults = true }

    override val handledTypes: Set<String> = setOf(
        MessageTypes.DIAGNOSTICS_REQUEST
    )

    private val _permissionHealth = MutableStateFlow(evaluatePermissionHealth())
    val permissionHealth: StateFlow<PermissionHealthSnapshot> = _permissionHealth.asStateFlow()

    private val _lastTelemetry = MutableStateFlow(DiagnosticsTelemetrySnapshot())
    val lastTelemetry: StateFlow<DiagnosticsTelemetrySnapshot> = _lastTelemetry.asStateFlow()

    fun refreshSnapshot(): DiagnosticsTelemetrySnapshot {
        val health = evaluatePermissionHealth()
        _permissionHealth.value = health

        val base = telemetryProvider()
        val uptimeSec = ((System.currentTimeMillis() - startedAtMs) / 1000L).coerceAtLeast(0L)
        val combinedWarnings = buildList {
            addAll(base.warnings)
            if (!health.batteryOptimizationIgnored) {
                add("Battery optimization is active — exempt DroidLink for reliable background reconnect.")
            }
            if (!health.allRequiredGranted) {
                val missing = health.items.filter { it.severity == PermissionSeverity.REQUIRED && !it.granted }
                    .joinToString(", ") { it.title }
                add("Missing required permissions: $missing")
            }
        }.distinct()

        val snapshot = base.copy(
            uptimeSeconds = if (base.uptimeSeconds > 0L) base.uptimeSeconds else uptimeSec,
            warnings = combinedWarnings
        )
        _lastTelemetry.value = snapshot
        return snapshot
    }

    fun evaluatePermissionHealth(): PermissionHealthSnapshot {
        val powerManager = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val batteryOptIgnored = runCatching {
            powerManager?.isIgnoringBatteryOptimizations(appContext.packageName) ?: false
        }.getOrDefault(false)

        val notifListenerGranted = runCatching {
            NotificationManagerCompat.getEnabledListenerPackages(appContext).contains(appContext.packageName)
        }.getOrDefault(false)

        val dndAccessGranted = runCatching {
            (appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)
                ?.isNotificationPolicyAccessGranted == true
        }.getOrDefault(false)

        val accessibilityGranted = DroidLinkAccessibilityService.isConnected.value

        val items = buildList {
            add(
                PermissionHealthItem(
                    id = "battery_optimization",
                    title = "Unrestricted Background Battery",
                    description = "Prevents Doze from killing background reconnects & Eco Standby.",
                    granted = batteryOptIgnored,
                    severity = PermissionSeverity.REQUIRED,
                    settingsAction = Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
                )
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                add(
                    PermissionHealthItem(
                        id = "post_notifications",
                        title = "Notifications",
                        description = "Shows connection status, transfers, and incoming calls.",
                        granted = hasPermission(Manifest.permission.POST_NOTIFICATIONS),
                        severity = PermissionSeverity.REQUIRED,
                        settingsAction = Settings.ACTION_APP_NOTIFICATION_SETTINGS
                    )
                )
            }
            add(
                PermissionHealthItem(
                    id = "bluetooth_proximity",
                    title = "Bluetooth Scan & Advertise",
                    description = "Enables BLE Proximity Wake, Auto-Lock, and Chipkao-Transfer.",
                    granted = hasPermission(Manifest.permission.BLUETOOTH_SCAN) &&
                        hasPermission(Manifest.permission.BLUETOOTH_ADVERTISE),
                    severity = PermissionSeverity.RECOMMENDED,
                    settingsAction = Settings.ACTION_APPLICATION_DETAILS_SETTINGS
                )
            )
            add(
                PermissionHealthItem(
                    id = "notification_listener",
                    title = "Notification Sync Access",
                    description = "Mirrors notifications with inline Reply, Mark as Read, and Archive.",
                    granted = notifListenerGranted,
                    severity = PermissionSeverity.RECOMMENDED,
                    settingsAction = Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS
                )
            )
            add(
                PermissionHealthItem(
                    id = "accessibility_service",
                    title = "Accessibility (Opt-In Control & Privacy Shield)",
                    description = "Enables Zero-ADB Mirror control, Privacy Shield, and background clipboard.",
                    granted = accessibilityGranted,
                    severity = PermissionSeverity.OPTIONAL,
                    settingsAction = Settings.ACTION_ACCESSIBILITY_SETTINGS
                )
            )
            add(
                PermissionHealthItem(
                    id = "dnd_policy",
                    title = "Do Not Disturb Sync",
                    description = "Syncs Focus / Do Not Disturb bidirectionally with Mac.",
                    granted = dndAccessGranted,
                    severity = PermissionSeverity.OPTIONAL,
                    settingsAction = Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS
                )
            )
        }

        val required = items.filter { it.severity == PermissionSeverity.REQUIRED }
        return PermissionHealthSnapshot(
            items = items,
            batteryOptimizationIgnored = batteryOptIgnored,
            healthyRequiredCount = required.count { it.granted },
            totalRequiredCount = required.size
        )
    }

    /**
     * Builds a direct Android Settings [Intent] for guided remediation of a [PermissionHealthItem].
     */
    fun buildRemediationIntent(item: PermissionHealthItem): Intent {
        return when (item.settingsAction) {
            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS -> Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:${appContext.packageName}")
            )
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS -> Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${appContext.packageName}")
            )
            Settings.ACTION_APP_NOTIFICATION_SETTINGS -> Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, appContext.packageName)
            }
            else -> Intent(item.settingsAction)
        }.apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }

    /**
     * Builds a privacy-safe, redacted JSON Diagnostic Bundle string ready for export/sharing.
     */
    fun buildSanitizedBundleJson(includeRecentLogs: Boolean = true): String {
        val snap = refreshSnapshot()
        val health = _permissionHealth.value
        val logs = if (includeRecentLogs) {
            DiagnosticBundleRedactor.redactLines(recentLogsProvider())
        } else {
            emptyList()
        }

        val bundle = SanitizedDiagnosticBundle(
            generatedAtMs = System.currentTimeMillis(),
            appVersion = snap.appVersion,
            protocolVersion = snap.protocolVersion,
            androidSdkInt = Build.VERSION.SDK_INT,
            transportMode = snap.transportMode,
            mtlsVerified = snap.mtlsVerified,
            peerFingerprintPrefix = snap.peerFingerprintPrefix.take(12),
            rttMs = snap.rttMs,
            ecoPowerState = snap.ecoPowerState,
            ecoPowerProfile = snap.ecoPowerProfile,
            bleActive = snap.bleActive,
            pendingOfflineQueueCount = snap.pendingOfflineQueueCount,
            uptimeSeconds = snap.uptimeSeconds,
            batteryOptimizationIgnored = health.batteryOptimizationIgnored,
            grantedPermissions = health.items.filter { it.granted }.map { it.id },
            missingPermissions = health.items.filterNot { it.granted }.map { it.id },
            warnings = snap.warnings.map { DiagnosticBundleRedactor.redact(it) },
            redactedRecentLogs = logs
        )
        return prettyJson.encodeToString(SanitizedDiagnosticBundle.serializer(), bundle)
    }

    /**
     * Exports the sanitized Diagnostic Bundle to a local cache JSON file for sharing.
     */
    fun exportSanitizedBundleToFile(
        outputDir: File = File(appContext.cacheDir, "diagnostics")
    ): File {
        outputDir.mkdirs()
        val outFile = File(outputDir, "droidlink-diagnostics-${System.currentTimeMillis()}.json")
        outFile.writeText(buildSanitizedBundleJson(includeRecentLogs = true))
        return outFile
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type != MessageTypes.DIAGNOSTICS_REQUEST) return
        val req = ProtocolCodec.decodePayload(envelope, DiagnosticsRequestPayload.serializer())
        val snap = refreshSnapshot()
        val report = DiagnosticsReportPayload(
            requestId = req.requestId,
            appVersion = snap.appVersion,
            protocolVersion = snap.protocolVersion,
            platform = "android",
            transportMode = snap.transportMode,
            rttMs = if (req.includeTransportMetrics) snap.rttMs else null,
            ecoPowerState = snap.ecoPowerState,
            ecoPowerProfile = snap.ecoPowerProfile,
            bleActive = snap.bleActive,
            pendingOfflineQueueCount = snap.pendingOfflineQueueCount,
            uptimeSeconds = snap.uptimeSeconds,
            warnings = snap.warnings
        )
        router.send(
            type = MessageTypes.DIAGNOSTICS_REPORT,
            payload = report,
            serializer = DiagnosticsReportPayload.serializer(),
            targetDeviceId = envelope.deviceId
        )
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
}
