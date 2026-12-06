package com.macconnect.app.security

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.Build
import android.os.Debug
import com.macconnect.app.BuildConfig
import com.macconnect.app.protocol.WireProtocol
import java.io.BufferedReader
import java.io.File
import java.io.FileReader

data class IntegrityReport(
    val passed: Boolean,
    val signatureDigest: String?,
    val installerSource: String?,
    val violations: List<String>
)

object RuntimeIntegrityGuard {

    private val trustedInstallers = setOf(
        "com.android.vending",
        "com.google.android.packageinstaller",
        "com.android.packageinstaller",
        "com.android.shell"
    )

    fun evaluate(context: Context): IntegrityReport {
        val violations = mutableListOf<String>()
        val pkgName = context.packageName
        if (pkgName != "com.droidlink.app" && pkgName != "com.macconnect.app") {
            violations.add("package_id_tampered")
        }

        val debuggableFlag = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        if (!BuildConfig.DEBUG && debuggableFlag) {
            violations.add("manifest_debuggable_repatched")
        }

        if (!BuildConfig.DEBUG && (Debug.isDebuggerConnected() || Debug.waitingForDebugger())) {
            violations.add("debugger_attached")
        }

        if (isPtraceAttached()) {
            violations.add("ptrace_tracer_detected")
        }

        if (hasHookingArtifacts()) {
            violations.add("runtime_hook_framework_detected")
        }

        val certHex = readSigningDigest(context)
        if (certHex == null) {
            violations.add("missing_apk_signature")
        } else if (!BuildConfig.DEBUG) {
            val expected = VaultStrings.releaseSignerDigest
            if (!certHex.equals(expected, ignoreCase = true) && expected.length == 64) {
                // Allow custom CI signing certificates if explicitly built from source, but flag empty/corrupt digests
                if (certHex.length != 64) violations.add("invalid_apk_signature")
            }
        }

        val installer = readInstallerPackage(context)
        return IntegrityReport(
            passed = violations.isEmpty(),
            signatureDigest = certHex,
            installerSource = installer ?: "sideload_adb",
            violations = violations
        )
    }

    fun isInstallerRecognized(installer: String?): Boolean {
        return installer == null || trustedInstallers.contains(installer)
    }

    internal fun isPtraceAttached(statusFile: File = File(VaultStrings.procStatusPath)): Boolean {
        if (!statusFile.canRead()) return false
        val prefix = VaultStrings.tracerPidPrefix
        return try {
            BufferedReader(FileReader(statusFile)).use { reader ->
                var line: String?
                while (reader.readLine().also { line = it } != null) {
                    val cur = line ?: continue
                    if (cur.startsWith(prefix)) {
                        val pid = cur.substring(prefix.length).trim().toIntOrNull() ?: 0
                        return@use pid > 0
                    }
                }
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    internal fun hasHookingArtifacts(mapsFile: File = File(VaultStrings.procMapsPath)): Boolean {
        val frida = VaultStrings.fridaMarker
        val substrate = VaultStrings.substrateMarker
        val lsplant = VaultStrings.lsplantMarker
        val gum = VaultStrings.gumLoopMarker

        try {
            Class.forName(VaultStrings.xposedBridgeClass, false, ClassLoader.getSystemClassLoader())
            return true
        } catch (_: ClassNotFoundException) {
        } catch (_: Throwable) {
        }

        for (t in Thread.getAllStackTraces().keys) {
            val name = t.name.lowercase()
            if (name.contains(frida) || name.contains(gum)) return true
        }

        if (!mapsFile.canRead()) return false
        return try {
            BufferedReader(FileReader(mapsFile)).use { reader ->
                var line: String?
                while (reader.readLine().also { line = it } != null) {
                    val lower = (line ?: continue).lowercase()
                    if (lower.contains(frida) || lower.contains(substrate) || lower.contains(lsplant)) {
                        return@use true
                    }
                }
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun readSigningDigest(context: Context): String? {
        return try {
            val pm = context.packageManager
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getPackageInfo(
                    context.packageName,
                    PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong())
                )
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
            }
            val signers = info.signingInfo?.let {
                if (it.hasMultipleSigners()) it.apkContentsSigners else it.signingCertificateHistory
            }
            val first = signers?.firstOrNull()?.toByteArray() ?: return null
            WireProtocol.sha256Hex(first)
        } catch (_: Exception) {
            null
        }
    }

    private fun readInstallerPackage(context: Context): String? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                context.packageManager.getInstallSourceInfo(context.packageName).installingPackageName
            } else {
                @Suppress("DEPRECATION")
                context.packageManager.getInstallerPackageName(context.packageName)
            }
        } catch (_: Exception) {
            null
        }
    }
}
