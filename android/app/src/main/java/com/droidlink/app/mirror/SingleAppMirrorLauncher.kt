// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.mirror

import android.content.Context
import android.content.Intent
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.MirrorStartPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.SingleAppMirrorLaunchPayload
import com.droidlink.app.protocol.SingleAppMirrorStatusPayload
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

data class LaunchableAndroidApp(
    val packageName: String,
    val appName: String,
    val activityName: String? = null
)

sealed class SingleAppLaunchDecision {
    data class Allowed(val packageName: String) : SingleAppLaunchDecision()
    data class Blocked(val code: String, val reason: String) : SingleAppLaunchDecision()
}

/**
 * `[FEAT-9]` Pure JVM/Android package allowlist & Privacy Shield exclusion evaluator for Single-App Mirror.
 */
object SingleAppMirrorValidator {
    fun isValidPackageName(packageName: String): Boolean {
        val trimmed = packageName.trim()
        if (trimmed.length < 3 || trimmed.length > 160) return false
        val segments = trimmed.split('.')
        if (segments.size < 2) return false
        for (segment in segments) {
            if (segment.isEmpty()) return false
            val first = segment[0]
            if (first !in 'a'..'z' && first !in 'A'..'Z') return false
            for (ch in segment) {
                val ok = ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9' || ch == '_'
                if (!ok) return false
            }
        }
        return true
    }

    fun evaluateLaunchPolicy(
        packageName: String,
        installedLaunchablePackages: Set<String>,
        isSensitivePackage: (String) -> Boolean
    ): SingleAppLaunchDecision {
        val normalized = packageName.trim()
        if (!isValidPackageName(normalized)) {
            return SingleAppLaunchDecision.Blocked(
                code = "INVALID_PACKAGE",
                reason = "Invalid Android package name '$normalized'"
            )
        }
        if (isSensitivePackage(normalized)) {
            return SingleAppLaunchDecision.Blocked(
                code = "PRIVACY_EXCLUDED",
                reason = "Blocked by Privacy Shield: sensitive app '$normalized' is excluded from mirroring"
            )
        }
        if (normalized !in installedLaunchablePackages) {
            return SingleAppLaunchDecision.Blocked(
                code = "NOT_INSTALLED",
                reason = "App '$normalized' is not installed or has no launcher activity"
            )
        }
        return SingleAppLaunchDecision.Allowed(normalized)
    }
}

/**
 * `[FEAT-9]` Single-App Mirror Launcher on Android.
 * - Queries launchable user apps safely via `ACTION_MAIN` + `CATEGORY_LAUNCHER` honoring `<queries>` in `AndroidManifest.xml` (Play-compliant).
 * - Enforces Privacy Shield sensitive-app exclusion (`[FEAT-18]`) before launching.
 * - Starts the requested app cleanly and coordinates with [ZeroAdbMirrorModule] for Zero-ADB streaming over mTLS.
 */
class SingleAppMirrorLauncher(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val isSensitivePackage: (String) -> Boolean,
    private val onRequestMirrorSession: (MirrorStartPayload, String) -> Unit = { _, _ -> },
    private val onAuditEvent: (eventType: String, actor: String, details: String) -> Unit = { _, _, _ -> },
    private val installedAppsProvider: (() -> List<LaunchableAndroidApp>)? = null,
    private val activityStarter: ((Context, String) -> Boolean)? = null
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext

    override val handledTypes: Set<String> = setOf(MessageTypes.SINGLE_APP_MIRROR_LAUNCH)

    private val _lastStatus = MutableStateFlow<SingleAppMirrorStatusPayload?>(null)
    val lastStatus: StateFlow<SingleAppMirrorStatusPayload?> = _lastStatus.asStateFlow()

    /**
     * Queries installed launchable apps honoring AndroidManifest.xml `<queries>` (zero `QUERY_ALL_PACKAGES`).
     */
    fun queryLaunchableApps(): List<LaunchableAndroidApp> {
        installedAppsProvider?.let { return it() }
        val pm = appContext.packageManager
        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = runCatching {
            pm.queryIntentActivities(mainIntent, 0)
        }.getOrDefault(emptyList())

        val seen = LinkedHashSet<String>()
        val result = mutableListOf<LaunchableAndroidApp>()
        for (info in resolved) {
            val act = info.activityInfo ?: continue
            val pkg = act.packageName ?: continue
            if (pkg == appContext.packageName || !seen.add(pkg)) continue
            val label = runCatching { info.loadLabel(pm).toString() }.getOrDefault(pkg)
            result.add(
                LaunchableAndroidApp(
                    packageName = pkg,
                    appName = label,
                    activityName = act.name
                )
            )
        }
        return result.sortedBy { it.appName.lowercase() }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type != MessageTypes.SINGLE_APP_MIRROR_LAUNCH) return
        val req = runCatching {
            ProtocolCodec.decodePayload(envelope, SingleAppMirrorLaunchPayload.serializer())
        }.getOrNull() ?: return

        launchPackageForMirror(req, requesterDeviceId = envelope.deviceId)
    }

    suspend fun launchPackageForMirror(
        request: SingleAppMirrorLaunchPayload,
        requesterDeviceId: String
    ): SingleAppMirrorStatusPayload {
        val launchable = queryLaunchableApps()
        val allowedSet = launchable.map { it.packageName }.toSet()

        val decision = SingleAppMirrorValidator.evaluateLaunchPolicy(
            packageName = request.packageName,
            installedLaunchablePackages = allowedSet,
            isSensitivePackage = isSensitivePackage
        )

        if (decision is SingleAppLaunchDecision.Blocked) {
            onAuditEvent(
                "SINGLE_APP_MIRROR_BLOCKED",
                requesterDeviceId,
                "code=${decision.code} pkg=${request.packageName}: ${decision.reason}"
            )
            val failed = SingleAppMirrorStatusPayload(
                sessionId = request.sessionId,
                packageName = request.packageName,
                active = false,
                fallbackFullScreen = false,
                errorMessage = decision.reason
            )
            _lastStatus.value = failed
            publishStatus(failed, requesterDeviceId)
            return failed
        }

        val launched = startLaunchableApp(request.packageName)
        if (!launched) {
            val failed = SingleAppMirrorStatusPayload(
                sessionId = request.sessionId,
                packageName = request.packageName,
                active = false,
                fallbackFullScreen = false,
                errorMessage = "Unable to launch '${request.packageName}'"
            )
            _lastStatus.value = failed
            onAuditEvent("SINGLE_APP_MIRROR_FAILED", requesterDeviceId, "pkg=${request.packageName}")
            publishStatus(failed, requesterDeviceId)
            return failed
        }

        // Coordinate with Zero-ADB Mirror session so MediaProjection streams the launched app over mTLS.
        val mirrorPayload = MirrorStartPayload(
            streamPort = request.streamPort.takeIf { it in 1024..65535 } ?: DroidLinkPorts.MIRROR_STREAM_PORT,
            maxWidth = request.virtualDisplayWidth.coerceIn(480, 2160),
            maxHeight = request.virtualDisplayHeight.coerceIn(640, 3840),
            fps = request.fps.coerceIn(15, 120),
            bitrateBps = request.bitrateBps.coerceIn(1_000_000, 25_000_000),
            includeAudio = true
        )
        onRequestMirrorSession(mirrorPayload, requesterDeviceId)

        val activeStatus = SingleAppMirrorStatusPayload(
            sessionId = request.sessionId,
            packageName = request.packageName,
            active = true,
            width = mirrorPayload.maxWidth,
            height = mirrorPayload.maxHeight,
            fallbackFullScreen = true,
            errorMessage = null
        )
        _lastStatus.value = activeStatus
        onAuditEvent(
            "SINGLE_APP_MIRROR_LAUNCHED",
            requesterDeviceId,
            "session=${request.sessionId} pkg=${request.packageName}"
        )
        publishStatus(activeStatus, requesterDeviceId)
        return activeStatus
    }

    private fun startLaunchableApp(packageName: String): Boolean {
        activityStarter?.let { return it(appContext, packageName) }
        val launchIntent = appContext.packageManager.getLaunchIntentForPackage(packageName) ?: return false
        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
        return runCatching {
            appContext.startActivity(launchIntent)
            true
        }.getOrDefault(false)
    }

    private suspend fun publishStatus(status: SingleAppMirrorStatusPayload, targetDeviceId: String) {
        runCatching {
            router.send(
                type = MessageTypes.SINGLE_APP_MIRROR_STATUS,
                payload = status,
                serializer = SingleAppMirrorStatusPayload.serializer(),
                targetDeviceId = targetDeviceId
            )
        }
    }
}
