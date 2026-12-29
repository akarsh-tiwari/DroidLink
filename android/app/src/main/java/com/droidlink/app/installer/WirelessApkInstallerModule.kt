// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.installer

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.droidlink.app.protocol.ApkInstallRequestPayload
import com.droidlink.app.protocol.ApkInstallStatusPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileInputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

sealed class ApkVerificationResult {
    data class Valid(
        val file: File,
        val fileName: String,
        val sha256Hex: String,
        val sizeBytes: Long
    ) : ApkVerificationResult()

    data class Rejected(val reason: String) : ApkVerificationResult()
}

/**
 * `[FEAT-14]` Pure cryptographic & structural verifier for Zero-ADB wireless `.apk` installs.
 * Enforces `.apk` extension, safe filename, bounded file size, and constant-time SHA-256 match
 * before a `PackageInstaller.Session` is ever created.
 */
object ApkInstallVerifier {
    const val MAX_APK_SIZE_BYTES: Long = 2L * 1024L * 1024L * 1024L // 2 GiB safety cap
    private val HEX_64_REGEX = Regex("^[0-9a-f]{64}$")

    fun isValidSha256Hex(raw: String): Boolean =
        HEX_64_REGEX.matches(normalizeHex(raw))

    fun isSafeApkFileName(fileName: String): Boolean {
        val trimmed = fileName.trim()
        if (trimmed.isEmpty()) return false
        if (trimmed.contains('/') || trimmed.contains('\\') || trimmed.contains("..") || trimmed.contains('\u0000')) {
            return false
        }
        return trimmed.lowercase(Locale.ROOT).endsWith(".apk")
    }

    fun verifyApkFile(
        file: File,
        expectedFileName: String,
        expectedSha256: String,
        expectedSizeBytes: Long
    ): ApkVerificationResult {
        if (!isSafeApkFileName(expectedFileName)) {
            return ApkVerificationResult.Rejected("Rejected non-APK or unsafe filename: $expectedFileName")
        }
        if (!file.exists() || !file.isFile) {
            return ApkVerificationResult.Rejected("Staged APK file not found on device")
        }
        val actualSize = file.length()
        if (actualSize <= 0L || actualSize > MAX_APK_SIZE_BYTES) {
            return ApkVerificationResult.Rejected("APK file size out of bounds ($actualSize bytes)")
        }
        if (expectedSizeBytes > 0L && actualSize != expectedSizeBytes) {
            return ApkVerificationResult.Rejected(
                "APK size mismatch (expected $expectedSizeBytes bytes, got $actualSize bytes)"
            )
        }

        val normalizedExpected = normalizeHex(expectedSha256)
        if (!HEX_64_REGEX.matches(normalizedExpected)) {
            return ApkVerificationResult.Rejected("Invalid or missing 64-hex SHA-256 checksum")
        }

        val actualSha = computeFileSha256(file)
        if (!constantTimeEquals(actualSha, normalizedExpected)) {
            return ApkVerificationResult.Rejected(
                "SHA-256 verification failed — APK may be corrupted or tampered"
            )
        }

        return ApkVerificationResult.Valid(
            file = file,
            fileName = expectedFileName.trim(),
            sha256Hex = actualSha,
            sizeBytes = actualSize
        )
    }

    fun computeFileSha256(file: File): String = runCatching {
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(65_536)
        FileInputStream(file).use { input ->
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
            }
        }
        digest.digest().joinToString("") { "%02x".format(it) }
    }.getOrDefault("")

    private fun normalizeHex(raw: String): String =
        raw.trim().replace(":", "").lowercase(Locale.ROOT)

    private fun constantTimeEquals(a: String, b: String): Boolean =
        MessageDigest.isEqual(a.toByteArray(StandardCharsets.UTF_8), b.toByteArray(StandardCharsets.UTF_8))
}

/**
 * `[FEAT-14]` Zero-ADB Wireless `.apk` Drag-and-Drop Installer backed by Android's
 * verified `PackageInstaller.Session` user-confirmation flow (zero `adb install`).
 */
class WirelessApkInstallerModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val resolveTransferredFile: suspend (transferId: String) -> File? = { null }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.APK_INSTALL_REQUEST
    )

    private val _installStatuses = MutableStateFlow<Map<String, ApkInstallStatusPayload>>(emptyMap())
    val installStatuses: StateFlow<Map<String, ApkInstallStatusPayload>> = _installStatuses.asStateFlow()

    private val pendingRequestsByTransferId = ConcurrentHashMap<String, Pair<ApkInstallRequestPayload, String>>()
    private val completedFilesByTransferId = ConcurrentHashMap<String, File>()
    private val peerByInstallId = ConcurrentHashMap<String, String>()

    init {
        ApkInstallResultReceiver.onInstallCallback = { installId, packageName, state, errorMessage ->
            scope.launch {
                val peerId = peerByInstallId[installId]
                emitStatus(
                    ApkInstallStatusPayload(
                        installId = installId,
                        packageName = packageName,
                        state = state,
                        errorMessage = errorMessage
                    ),
                    targetDeviceId = peerId
                )
            }
        }
    }

    /**
     * Called by `ParallelChunkedTransferEngine` when any inbound transfer completes & passes SHA-256.
     * If a matching `APK_INSTALL_REQUEST` is waiting on this `transferId`, immediately verifies
     * and launches the `PackageInstaller.Session` prompt.
     */
    fun onFileTransferCompleted(transferId: String, file: File) {
        completedFilesByTransferId[transferId] = file
        val pending = pendingRequestsByTransferId.remove(transferId) ?: return
        scope.launch {
            executeVerifiedInstall(pending.first, file, pending.second)
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type != MessageTypes.APK_INSTALL_REQUEST) return
        val req = ProtocolCodec.decodePayload(envelope, ApkInstallRequestPayload.serializer())
        peerByInstallId[req.installId] = envelope.deviceId

        emitStatus(
            ApkInstallStatusPayload(
                installId = req.installId,
                packageName = req.packageName,
                state = STATE_VERIFYING
            ),
            targetDeviceId = envelope.deviceId
        )

        val stagedFile = completedFilesByTransferId[req.transferId] ?: resolveTransferredFile(req.transferId)
        if (stagedFile == null || !stagedFile.exists()) {
            // Transfer may still be finishing its final chunk; park request until onFileTransferCompleted fires.
            pendingRequestsByTransferId[req.transferId] = req to envelope.deviceId
            return
        }

        executeVerifiedInstall(req, stagedFile, envelope.deviceId)
    }

    /**
     * Verifies the staged `.apk` SHA-256 and streams it into an Android `PackageInstaller.Session`,
     * requiring explicit system user confirmation (never silent install, zero ADB).
     */
    suspend fun executeVerifiedInstall(
        request: ApkInstallRequestPayload,
        apkFile: File,
        peerDeviceId: String
    ): ApkInstallStatusPayload = withContext(Dispatchers.IO) {
        val verification = ApkInstallVerifier.verifyApkFile(
            file = apkFile,
            expectedFileName = request.fileName,
            expectedSha256 = request.sha256,
            expectedSizeBytes = request.sizeBytes
        )

        if (verification is ApkVerificationResult.Rejected) {
            val failed = ApkInstallStatusPayload(
                installId = request.installId,
                packageName = request.packageName,
                state = STATE_FAILED,
                errorMessage = verification.reason
            )
            emitStatus(failed, peerDeviceId)
            return@withContext failed
        }

        if (!appContext.packageManager.canRequestPackageInstalls()) {
            val permStatus = ApkInstallStatusPayload(
                installId = request.installId,
                packageName = request.packageName,
                state = STATE_PERMISSION_REQUIRED,
                errorMessage = "Enable 'Install unknown apps' for DroidLink in Android Settings"
            )
            emitStatus(permStatus, peerDeviceId)
            runCatching {
                val settingsIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${appContext.packageName}")
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                appContext.startActivity(settingsIntent)
            }
            return@withContext permStatus
        }

        val valid = verification as ApkVerificationResult.Valid
        return@withContext runCatching {
            val packageInstaller = appContext.packageManager.packageInstaller
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                setSize(valid.sizeBytes)
                request.packageName?.takeIf { it.isNotBlank() }?.let { setAppPackageName(it) }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
                }
            }

            val sessionId = packageInstaller.createSession(params)
            packageInstaller.openSession(sessionId).use { session ->
                session.openWrite("droidlink_${request.installId}.apk", 0L, valid.sizeBytes).use { out ->
                    FileInputStream(valid.file).use { input ->
                        val buffer = ByteArray(65_536)
                        while (true) {
                            val read = input.read(buffer)
                            if (read <= 0) break
                            out.write(buffer, 0, read)
                        }
                    }
                    session.fsync(out)
                }

                val callbackIntent = Intent(appContext, ApkInstallResultReceiver::class.java).apply {
                    action = ACTION_APK_INSTALL_RESULT
                    putExtra(EXTRA_INSTALL_ID, request.installId)
                    putExtra(EXTRA_PACKAGE_NAME, request.packageName)
                }
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                val statusReceiver = PendingIntent.getBroadcast(
                    appContext,
                    sessionId,
                    callbackIntent,
                    flags
                )
                session.commit(statusReceiver.intentSender)
            }

            val prompting = ApkInstallStatusPayload(
                installId = request.installId,
                packageName = request.packageName,
                state = STATE_PROMPTING_USER
            )
            emitStatus(prompting, peerDeviceId)
            prompting
        }.getOrElse { err ->
            val failed = ApkInstallStatusPayload(
                installId = request.installId,
                packageName = request.packageName,
                state = STATE_FAILED,
                errorMessage = err.message ?: "PackageInstaller session failed"
            )
            emitStatus(failed, peerDeviceId)
            failed
        }
    }

    private suspend fun emitStatus(status: ApkInstallStatusPayload, targetDeviceId: String?) {
        _installStatuses.value = _installStatuses.value + (status.installId to status)
        runCatching {
            router.send(
                type = MessageTypes.APK_INSTALL_STATUS,
                payload = status,
                serializer = ApkInstallStatusPayload.serializer(),
                targetDeviceId = targetDeviceId
            )
        }
    }

    companion object {
        const val ACTION_APK_INSTALL_RESULT = "com.droidlink.app.action.APK_INSTALL_RESULT"
        const val EXTRA_INSTALL_ID = "extra_install_id"
        const val EXTRA_PACKAGE_NAME = "extra_package_name"

        const val STATE_VERIFYING = "verifying"
        const val STATE_PROMPTING_USER = "prompting_user"
        const val STATE_INSTALLED = "installed"
        const val STATE_FAILED = "failed"
        const val STATE_PERMISSION_REQUIRED = "permission_required"
    }
}

/**
 * Receives `PackageInstaller.Session.commit` status callbacks and launches the Android
 * system confirmation prompt (`STATUS_PENDING_USER_ACTION`) safely.
 */
class ApkInstallResultReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val installId = intent.getStringExtra(WirelessApkInstallerModule.EXTRA_INSTALL_ID).orEmpty()
        val pkgName = intent.getStringExtra(PackageInstaller.EXTRA_PACKAGE_NAME)
            ?: intent.getStringExtra(WirelessApkInstallerModule.EXTRA_PACKAGE_NAME)
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)

        when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirmIntent: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }
                if (confirmIntent != null) {
                    confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    runCatching { context.startActivity(confirmIntent) }
                }
                onInstallCallback?.invoke(
                    installId,
                    pkgName,
                    WirelessApkInstallerModule.STATE_PROMPTING_USER,
                    null
                )
            }

            PackageInstaller.STATUS_SUCCESS -> {
                onInstallCallback?.invoke(
                    installId,
                    pkgName,
                    WirelessApkInstallerModule.STATE_INSTALLED,
                    null
                )
            }

            PackageInstaller.STATUS_FAILURE_ABORTED -> {
                onInstallCallback?.invoke(
                    installId,
                    pkgName,
                    WirelessApkInstallerModule.STATE_FAILED,
                    message ?: "Installation cancelled by user"
                )
            }

            else -> {
                onInstallCallback?.invoke(
                    installId,
                    pkgName,
                    WirelessApkInstallerModule.STATE_FAILED,
                    message ?: "Package installation failed (status=$status)"
                )
            }
        }
    }

    companion object {
        @Volatile
        var onInstallCallback: ((installId: String, packageName: String?, state: String, errorMessage: String?) -> Unit)? = null
    }
}
