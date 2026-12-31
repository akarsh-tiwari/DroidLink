// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.update

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.text.format.Formatter
import androidx.annotation.Keep
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Download
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.InstallMobile
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Security
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import com.macconnect.app.BuildConfig
import com.macconnect.app.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.net.URI
import java.security.MessageDigest
import java.text.DateFormat
import java.util.Date
import java.util.concurrent.TimeUnit
import kotlin.coroutines.coroutineContext

// =============================================================================
// 1. GitHub Release DTOs (R8-Safe @Keep + @Serializable)
// =============================================================================

@Keep
@Serializable
data class GitHubReleaseDto(
    @SerialName("tag_name") val tagName: String = "",
    val name: String? = null,
    val body: String? = null,
    val draft: Boolean = false,
    val prerelease: Boolean = false,
    @SerialName("html_url") val htmlUrl: String = "",
    @SerialName("published_at") val publishedAt: String? = null,
    val assets: List<GitHubAssetDto> = emptyList()
)

@Keep
@Serializable
data class GitHubAssetDto(
    val name: String = "",
    @SerialName("browser_download_url") val browserDownloadUrl: String = "",
    val size: Long = 0L,
    @SerialName("content_type") val contentType: String? = null,
    val digest: String? = null
)

// =============================================================================
// 2. Semantic Version, Host Allowlist, Release-Notes Filter & SHA-256 Policy
// =============================================================================

data class SemanticVersion(
    val major: Int,
    val minor: Int,
    val patch: Int,
    val preRelease: String? = null
) : Comparable<SemanticVersion> {
    override fun compareTo(other: SemanticVersion): Int {
        if (major != other.major) return major.compareTo(other.major)
        if (minor != other.minor) return minor.compareTo(other.minor)
        if (patch != other.patch) return patch.compareTo(other.patch)
        return when {
            preRelease == null && other.preRelease == null -> 0
            preRelease == null && other.preRelease != null -> 1
            preRelease != null && other.preRelease == null -> -1
            else -> preRelease!!.compareTo(other.preRelease!!)
        }
    }

    val canonicalCore: String
        get() = "$major.$minor.$patch"
}

object GitHubUpdatePolicy {
    const val REPOSITORY_SLUG: String = "akarsh-tiwari/droidlink"
    const val LATEST_RELEASE_URL: String =
        "https://api.github.com/repos/akarsh-tiwari/droidlink/releases/latest"
    const val CHECK_THROTTLE_MS: Long = 24L * 60L * 60L * 1000L
    const val MAX_REDIRECTS: Int = 5
    const val STRICT_MODE_PAUSED_MESSAGE: String =
        "Update checks paused while LAN-Only Strict Mode is enabled"

    val ALLOWED_HOSTS: Set<String> = setOf(
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com"
    )

    val json: Json = Json {
        ignoreUnknownKeys = true
        coerceInputValues = true
        isLenient = true
    }

    private val semVerRegex = Regex(
        pattern = """^[vV]?(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$"""
    )

    private val headingVersionRegex = Regex(
        pattern = """\b[vV]?(\d+\.\d+(?:\.\d+)?)\b"""
    )

    private val markdownHeadingRegex = Regex(
        pattern = """^(#{1,6})\s+(.+?)\s*$"""
    )

    private val horizontalRuleRegex = Regex(
        pattern = """^\s*([-*_])\1{2,}\s*$"""
    )

    private val olderHistoryHeadingKeywords = listOf(
        "previous updates",
        "previous releases",
        "older releases",
        "older updates",
        "prior releases",
        "prior updates",
        "changelog history",
        "release history",
        "past releases",
        "earlier versions",
        "full changelog",
        "previous versions"
    )

    private val sha256HexRegex = Regex("""^[0-9a-fA-F]{64}$""")

    fun parseSemVer(raw: String): SemanticVersion? {
        val trimmed = raw.trim()
        val match = semVerRegex.matchEntire(trimmed) ?: return null
        val major = match.groupValues[1].toIntOrNull() ?: return null
        val minor = match.groupValues[2].toIntOrNull() ?: return null
        val patch = match.groupValues[3].takeIf { it.isNotEmpty() }?.toIntOrNull() ?: 0
        val pre = match.groupValues[4].takeIf { it.isNotEmpty() }
        return SemanticVersion(major, minor, patch, pre)
    }

    fun isNewerVersion(candidateTag: String, currentVersion: String): Boolean {
        val candidate = parseSemVer(candidateTag) ?: return false
        val current = parseSemVer(currentVersion) ?: return false
        return candidate > current
    }

    fun isAllowedHttpsUrl(rawUrl: String): Boolean {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return false
        val uri = runCatching { URI(trimmed) }.getOrNull() ?: return false
        if (!uri.scheme.equals("https", ignoreCase = true)) return false
        if (!uri.userInfo.isNullOrEmpty()) return false
        val host = uri.host?.lowercase()?.trimEnd('.') ?: return false
        return host in ALLOWED_HOSTS
    }

    /**
     * Pure current-version-only release notes extractor (`[FEAT-24]`).
     * Extracts ONLY the section belonging to [targetVersion] (or the leading current block
     * before any older-version heading or history section) and strips all prior-version history.
     * Never falls back to older release content.
     */
    fun extractCurrentReleaseNotes(body: String, targetVersion: String): String {
        val displayTag = targetVersion.trim().ifEmpty { "this release" }
        val fallback = "No release notes published for $displayTag."
        val normalizedBody = body.replace("\r\n", "\n").replace('\r', '\n').trim()
        if (normalizedBody.isEmpty()) return fallback

        val targetCore = parseSemVer(targetVersion)?.canonicalCore
            ?: targetVersion.trim().removePrefix("v").removePrefix("V").substringBefore('+').substringBefore('-')
        val lines = normalizedBody.split('\n')

        fun headingLevel(line: String): Int? = markdownHeadingRegex.matchEntire(line.trim())?.groupValues?.get(1)?.length

        fun isOlderHistoryHeading(line: String): Boolean {
            val headingText = markdownHeadingRegex.matchEntire(line.trim())?.groupValues?.get(2)?.lowercase()
                ?: return false
            return olderHistoryHeadingKeywords.any { headingText.contains(it) }
        }

        fun versionInHeading(line: String): String? {
            val headingText = markdownHeadingRegex.matchEntire(line.trim())?.groupValues?.get(2)
                ?: return null
            val match = headingVersionRegex.find(headingText) ?: return null
            return parseSemVer(match.groupValues[1])?.canonicalCore ?: match.groupValues[1]
        }

        fun versionInStandaloneLine(line: String): String? {
            val trimmed = line.trim().trim('*', '_', '[', ']', '(', ')', ':')
            if (trimmed.isEmpty() || trimmed.length > 64) return null
            val match = headingVersionRegex.find(trimmed) ?: return null
            // Only treat as version boundary line if the line is primarily a version header/title
            val lower = trimmed.lowercase()
            val looksLikeBoundary = lower.startsWith("v") ||
                lower.startsWith("version") ||
                lower.startsWith("release") ||
                lower.startsWith("droidlink") ||
                lower.startsWith(match.groupValues[1]) ||
                olderHistoryHeadingKeywords.any { lower.contains(it) }
            if (!looksLikeBoundary) return null
            return parseSemVer(match.groupValues[1])?.canonicalCore ?: match.groupValues[1]
        }

        // First check if a markdown heading explicitly names targetVersion
        val matchingHeadingIndex = lines.indexOfFirst { line ->
            val v = versionInHeading(line)
            v != null && targetCore.isNotEmpty() && v == targetCore
        }

        val collected = mutableListOf<String>()
        if (matchingHeadingIndex >= 0) {
            val startLevel = headingLevel(lines[matchingHeadingIndex]) ?: 2
            collected.add(lines[matchingHeadingIndex])
            var idx = matchingHeadingIndex + 1
            while (idx < lines.size) {
                val line = lines[idx]
                if (isOlderHistoryHeading(line)) break
                val hLevel = headingLevel(line)
                val hVersion = versionInHeading(line)
                if (hVersion != null && hVersion != targetCore) break
                if (hLevel != null && hLevel <= startLevel && hVersion != null && hVersion != targetCore) break
                if (horizontalRuleRegex.matches(line)) {
                    val nextNonBlank = ((idx + 1) until lines.size)
                        .firstOrNull { lines[it].isNotBlank() }
                        ?.let { lines[it] }
                    if (nextNonBlank != null) {
                        val nextHeadingVer = versionInHeading(nextNonBlank) ?: versionInStandaloneLine(nextNonBlank)
                        if (isOlderHistoryHeading(nextNonBlank) || (nextHeadingVer != null && nextHeadingVer != targetCore)) {
                            break
                        }
                    }
                }
                collected.add(line)
                idx++
            }
        } else {
            var idx = 0
            while (idx < lines.size) {
                val line = lines[idx]
                if (isOlderHistoryHeading(line)) break
                val hVersion = versionInHeading(line)
                if (hVersion != null && targetCore.isNotEmpty() && hVersion != targetCore) break
                if (horizontalRuleRegex.matches(line)) {
                    val nextNonBlank = ((idx + 1) until lines.size)
                        .firstOrNull { lines[it].isNotBlank() }
                        ?.let { lines[it] }
                    if (nextNonBlank != null) {
                        val nextVer = versionInHeading(nextNonBlank) ?: versionInStandaloneLine(nextNonBlank)
                        if (isOlderHistoryHeading(nextNonBlank) ||
                            (nextVer != null && targetCore.isNotEmpty() && nextVer != targetCore)
                        ) {
                            break
                        }
                    }
                }
                collected.add(line)
                idx++
            }
        }

        // Trim trailing blank lines and dangling horizontal rules
        while (collected.isNotEmpty() &&
            (collected.last().isBlank() || horizontalRuleRegex.matches(collected.last()))
        ) {
            collected.removeAt(collected.lastIndex)
        }
        while (collected.isNotEmpty() && collected.first().isBlank()) {
            collected.removeAt(0)
        }

        val result = collected.joinToString("\n").trim()
        return result.ifEmpty { fallback }
    }

    /**
     * Selects the best release `.apk` asset (preferring universal or arm64 release builds)
     * and ignoring debug, unsigned, and checksum files.
     */
    fun selectAndroidApkAsset(
        assets: List<GitHubAssetDto>,
        preferredAbis: List<String> = Build.SUPPORTED_ABIS?.toList().orEmpty()
    ): GitHubAssetDto? {
        val candidates = assets.filter { asset ->
            val lower = asset.name.lowercase()
            lower.endsWith(".apk") &&
                !lower.contains("debug") &&
                !lower.contains("unsigned") &&
                !lower.contains("sha256") &&
                isAllowedHttpsUrl(asset.browserDownloadUrl)
        }
        if (candidates.isEmpty()) return null
        val prefersArm64 = preferredAbis.any { it.contains("arm64", ignoreCase = true) }

        fun score(asset: GitHubAssetDto): Int {
            val lower = asset.name.lowercase()
            var s = 0
            if (lower.contains("release")) s += 30
            if (lower.contains("universal")) s += 25
            if (prefersArm64 && (lower.contains("arm64") || lower.contains("aarch64"))) s += 22
            if (!lower.contains("armeabi") && !lower.contains("x86") && !lower.contains("arm64")) s += 20
            if (lower.contains("x86") && prefersArm64) s -= 15
            if (lower.contains("droidlink")) s += 5
            return s
        }

        return candidates.maxByOrNull { score(it) }
    }

    /**
     * Selects the best SHA-256 checksum asset (`SHA256SUMS.txt`, `SHA256SUMS-android.txt`, or `*.sha256`).
     */
    fun selectChecksumAsset(
        assets: List<GitHubAssetDto>,
        targetApkName: String? = null
    ): GitHubAssetDto? {
        val candidates = assets.filter { asset ->
            val lower = asset.name.lowercase()
            (lower == "sha256sums.txt" ||
                lower == "sha256sums-android.txt" ||
                lower.endsWith(".sha256") ||
                lower.endsWith(".sha256.txt") ||
                (lower.contains("sha256") && lower.endsWith(".txt"))) &&
                isAllowedHttpsUrl(asset.browserDownloadUrl)
        }
        if (candidates.isEmpty()) return null

        val lowerTarget = targetApkName?.lowercase()
        return candidates.maxByOrNull { asset ->
            val lower = asset.name.lowercase()
            when {
                lowerTarget != null && lower == "$lowerTarget.sha256" -> 100
                lower == "sha256sums.txt" -> 90
                lower == "sha256sums-android.txt" -> 85
                lower.contains("android") -> 70
                lower.endsWith(".sha256") -> 50
                else -> 30
            }
        }
    }

    fun parseAssetDigestSha256(digest: String?): String? {
        val raw = digest?.trim() ?: return null
        val hex = if (raw.startsWith("sha256:", ignoreCase = true)) {
            raw.substring(7).trim()
        } else {
            return null
        }
        return hex.lowercase().takeIf { sha256HexRegex.matches(it) }
    }

    fun parseExpectedSha256(checksumText: String, targetFileName: String): String? {
        val normalizedTarget = File(targetFileName).name.lowercase()
        val lines = checksumText.replace("\r\n", "\n").split('\n')
        val standaloneHashes = mutableListOf<String>()
        for (rawLine in lines) {
            val line = rawLine.trim()
            if (line.isEmpty() || line.startsWith("#")) continue
            val parts = line.split(Regex("\\s+"), limit = 2)
            val hash = parts[0].lowercase()
            if (!sha256HexRegex.matches(hash)) continue
            if (parts.size == 1) {
                standaloneHashes.add(hash)
            } else {
                val fileToken = parts[1].trim().removePrefix("*").removePrefix("./")
                val candidateName = File(fileToken).name.lowercase()
                if (candidateName == normalizedTarget) {
                    return hash
                }
            }
        }
        return standaloneHashes.singleOrNull()
    }

    fun computeFileSha256(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        FileInputStream(file).use { input ->
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                md.update(buffer, 0, read)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    fun constantTimeEqualsHex(a: String, b: String): Boolean {
        val ab = a.lowercase().toByteArray(Charsets.UTF_8)
        val bb = b.lowercase().toByteArray(Charsets.UTF_8)
        return MessageDigest.isEqual(ab, bb)
    }

    fun sanitizeFileName(name: String): String {
        val base = File(name).name.replace(Regex("[^A-Za-z0-9._-]"), "_")
        return base.ifBlank { "DroidLink-update.apk" }
    }
}

// =============================================================================
// 3. Domain State & Testable HTTP Transport
// =============================================================================

data class ReleaseUpdateInfo(
    val tagName: String,
    val versionName: String,
    val title: String,
    val currentNotes: String,
    val htmlUrl: String,
    val publishedAt: String?,
    val apkAsset: GitHubAssetDto?,
    val checksumAsset: GitHubAssetDto?
)

sealed interface UpdateUiState {
    data object Idle : UpdateUiState
    data object Checking : UpdateUiState
    data class UpToDate(
        val currentVersion: String,
        val checkedAtMs: Long
    ) : UpdateUiState
    data class UpdateAvailable(
        val release: ReleaseUpdateInfo
    ) : UpdateUiState
    data class Downloading(
        val release: ReleaseUpdateInfo,
        val progressPct: Int,
        val bytesRead: Long,
        val totalBytes: Long
    ) : UpdateUiState
    data class Verifying(
        val release: ReleaseUpdateInfo
    ) : UpdateUiState
    data class ReadyToInstall(
        val release: ReleaseUpdateInfo,
        val file: File,
        val verified: Boolean,
        val sha256Hex: String
    ) : UpdateUiState
    data class PausedByStrictMode(
        val message: String = GitHubUpdatePolicy.STRICT_MODE_PAUSED_MESSAGE
    ) : UpdateUiState
    data class Error(
        val message: String,
        val release: ReleaseUpdateInfo? = null
    ) : UpdateUiState
}

data class HttpTextResponse(
    val statusCode: Int,
    val body: String
)

interface UpdateHttpTransport {
    suspend fun getText(url: String, userAgent: String, acceptHeader: String): HttpTextResponse
    suspend fun downloadToFile(
        url: String,
        userAgent: String,
        destination: File,
        onProgress: (bytesRead: Long, totalBytes: Long) -> Unit
    )
}

class SecurityRedirectException(message: String) : IOException(message)

/**
 * Zero-telemetry OkHttp transport enforcing HTTPS host allowlist on both initial URLs
 * and every HTTP redirect hop, sending strictly `User-Agent` and `Accept` headers.
 */
class OkHttpUpdateTransport(
    private val client: OkHttpClient = OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()
) : UpdateHttpTransport {

    private fun resolveAllowedRedirect(currentUrl: String, locationHeader: String): String {
        val resolved = runCatching { URI(currentUrl).resolve(locationHeader).toString() }
            .getOrElse { throw SecurityRedirectException("Blocked malformed redirect target") }
        if (!GitHubUpdatePolicy.isAllowedHttpsUrl(resolved)) {
            throw SecurityRedirectException("Blocked untrusted redirect host")
        }
        return resolved
    }

    private fun executeWithValidatedRedirects(
        initialUrl: String,
        userAgent: String,
        acceptHeader: String?
    ): okhttp3.Response {
        if (!GitHubUpdatePolicy.isAllowedHttpsUrl(initialUrl)) {
            throw SecurityRedirectException("Blocked untrusted update URL")
        }
        var currentUrl = initialUrl
        for (hop in 0..GitHubUpdatePolicy.MAX_REDIRECTS) {
            val reqBuilder = Request.Builder()
                .url(currentUrl)
                .header("User-Agent", userAgent)
            if (acceptHeader != null) {
                reqBuilder.header("Accept", acceptHeader)
            }
            val response = client.newCall(reqBuilder.build()).execute()
            if (response.code in 300..399) {
                val location = response.header("Location")
                response.close()
                if (location.isNullOrBlank()) {
                    throw IOException("Empty redirect response from update server")
                }
                if (hop == GitHubUpdatePolicy.MAX_REDIRECTS) {
                    throw IOException("Too many redirects while fetching update")
                }
                currentUrl = resolveAllowedRedirect(currentUrl, location)
                continue
            }
            return response
        }
        throw IOException("Redirect limit exceeded")
    }

    override suspend fun getText(
        url: String,
        userAgent: String,
        acceptHeader: String
    ): HttpTextResponse = withContext(Dispatchers.IO) {
        executeWithValidatedRedirects(url, userAgent, acceptHeader).use { response ->
            val bodyStr = response.body?.string().orEmpty()
            HttpTextResponse(statusCode = response.code, body = bodyStr)
        }
    }

    override suspend fun downloadToFile(
        url: String,
        userAgent: String,
        destination: File,
        onProgress: (bytesRead: Long, totalBytes: Long) -> Unit
    ) = withContext(Dispatchers.IO) {
        executeWithValidatedRedirects(url, userAgent, null).use { response ->
            if (!response.isSuccessful) {
                throw IOException("Download failed (HTTP ${response.code})")
            }
            val body = response.body ?: throw IOException("Empty response body")
            val totalBytes = body.contentLength()
            destination.parentFile?.mkdirs()
            val buffer = ByteArray(32 * 1024)
            var bytesReadTotal = 0L
            body.byteStream().use { input ->
                FileOutputStream(destination).use { output ->
                    while (coroutineContext.isActive) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        output.write(buffer, 0, read)
                        bytesReadTotal += read
                        onProgress(bytesReadTotal, totalBytes)
                    }
                    output.flush()
                }
            }
            if (!coroutineContext.isActive) {
                destination.delete()
                throw CancellationException("Download canceled")
            }
        }
    }
}

// =============================================================================
// 4. GitHubAppUpdater Coordinator
// =============================================================================

class GitHubAppUpdater(
    context: Context,
    val currentVersion: String = BuildConfig.VERSION_NAME,
    private val lanOnlyStrictModeProvider: () -> Boolean,
    private val onAuditEvent: (eventType: String, actor: String, details: String) -> Unit = { _, _, _ -> },
    private val transport: UpdateHttpTransport = OkHttpUpdateTransport(),
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val updatesDirOverride: File? = null
) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + ioDispatcher)

    private val updatesDir: File
        get() = updatesDirOverride ?: File(appContext.cacheDir, "updates")

    private val _uiState = MutableStateFlow<UpdateUiState>(
        if (lanOnlyStrictModeProvider()) UpdateUiState.PausedByStrictMode() else UpdateUiState.Idle
    )
    val uiState: StateFlow<UpdateUiState> = _uiState.asStateFlow()

    private val _autoCheckEnabled = MutableStateFlow(prefs.getBoolean(KEY_AUTO_CHECK_ENABLED, true))
    val autoCheckEnabled: StateFlow<Boolean> = _autoCheckEnabled.asStateFlow()

    private val _lastCheckedEpochMs = MutableStateFlow(prefs.getLong(KEY_LAST_CHECK_MS, 0L))
    val lastCheckedEpochMs: StateFlow<Long> = _lastCheckedEpochMs.asStateFlow()

    private val _skippedReleaseTag = MutableStateFlow(prefs.getString(KEY_SKIPPED_TAG, null))
    val skippedReleaseTag: StateFlow<String?> = _skippedReleaseTag.asStateFlow()

    private val _bannerDismissedForSession = MutableStateFlow(false)
    val bannerDismissedForSession: StateFlow<Boolean> = _bannerDismissedForSession.asStateFlow()

    private var activeCheckJob: Job? = null
    private var activeDownloadJob: Job? = null

    init {
        cleanupStaleUpdates()
    }

    val staticUserAgent: String
        get() = "DroidLink/$currentVersion"

    fun setAutoCheckEnabled(enabled: Boolean) {
        _autoCheckEnabled.value = enabled
        prefs.edit().putBoolean(KEY_AUTO_CHECK_ENABLED, enabled).apply()
    }

    fun onStrictModeChanged(enabled: Boolean) {
        if (enabled) {
            cancelDownload()
            activeCheckJob?.cancel()
            _uiState.value = UpdateUiState.PausedByStrictMode()
        } else if (_uiState.value is UpdateUiState.PausedByStrictMode) {
            _uiState.value = UpdateUiState.Idle
        }
    }

    fun dismissBannerForSession() {
        _bannerDismissedForSession.value = true
    }

    fun skipVersion(tagName: String) {
        val trimmed = tagName.trim()
        if (trimmed.isEmpty()) return
        _skippedReleaseTag.value = trimmed
        prefs.edit().putString(KEY_SKIPPED_TAG, trimmed).apply()
        _bannerDismissedForSession.value = true
        _uiState.value = UpdateUiState.UpToDate(currentVersion, _lastCheckedEpochMs.value)
    }

    fun clearSkippedVersion() {
        _skippedReleaseTag.value = null
        prefs.edit().remove(KEY_SKIPPED_TAG).apply()
    }

    /**
     * Event-driven foreground/launch hook (zero polling loops, zero WorkManager periodic wakeups).
     * Throttled to at most once every 24 hours.
     */
    fun onAppForegrounded() {
        if (lanOnlyStrictModeProvider()) {
            _uiState.value = UpdateUiState.PausedByStrictMode()
            return
        }
        if (!_autoCheckEnabled.value) return
        val current = _uiState.value
        if (current is UpdateUiState.Downloading ||
            current is UpdateUiState.Verifying ||
            current is UpdateUiState.ReadyToInstall
        ) {
            return
        }
        triggerCheck(manual = false)
    }

    fun triggerCheck(manual: Boolean = true) {
        if (lanOnlyStrictModeProvider()) {
            _uiState.value = UpdateUiState.PausedByStrictMode()
            return
        }
        if (!manual && !_autoCheckEnabled.value) return
        activeCheckJob?.cancel()
        activeCheckJob = scope.launch {
            checkForUpdatesSync(manual = manual)
        }
    }

    suspend fun checkForUpdatesSync(manual: Boolean = false): UpdateUiState {
        if (lanOnlyStrictModeProvider()) {
            val paused = UpdateUiState.PausedByStrictMode()
            _uiState.value = paused
            return paused
        }

        val now = clockMs()
        val lastCheck = _lastCheckedEpochMs.value
        if (!manual) {
            if (!_autoCheckEnabled.value) return _uiState.value
            if (lastCheck > 0L && (now - lastCheck) in 0L until GitHubUpdatePolicy.CHECK_THROTTLE_MS) {
                return _uiState.value
            }
        }

        _uiState.value = UpdateUiState.Checking

        return try {
            val response = transport.getText(
                url = GitHubUpdatePolicy.LATEST_RELEASE_URL,
                userAgent = staticUserAgent,
                acceptHeader = "application/vnd.github+json"
            )
            when (response.statusCode) {
                200 -> {
                    val dto = GitHubUpdatePolicy.json.decodeFromString(
                        GitHubReleaseDto.serializer(),
                        response.body
                    )
                    recordCheckTimestamp(now)

                    if (dto.draft || dto.prerelease) {
                        val upToDate = UpdateUiState.UpToDate(currentVersion, now)
                        _uiState.value = upToDate
                        return upToDate
                    }

                    val parsedCandidate = GitHubUpdatePolicy.parseSemVer(dto.tagName)
                    if (parsedCandidate == null ||
                        parsedCandidate.preRelease != null ||
                        !GitHubUpdatePolicy.isNewerVersion(dto.tagName, currentVersion)
                    ) {
                        val upToDate = UpdateUiState.UpToDate(currentVersion, now)
                        _uiState.value = upToDate
                        return upToDate
                    }

                    val skipped = _skippedReleaseTag.value
                    if (!manual && !skipped.isNullOrBlank() && skipped.equals(dto.tagName, ignoreCase = true)) {
                        val suppressed = UpdateUiState.UpToDate(currentVersion, now)
                        _uiState.value = suppressed
                        return suppressed
                    }

                    val apkAsset = GitHubUpdatePolicy.selectAndroidApkAsset(dto.assets)
                    val checksumAsset = GitHubUpdatePolicy.selectChecksumAsset(dto.assets, apkAsset?.name)
                    val filteredNotes = GitHubUpdatePolicy.extractCurrentReleaseNotes(
                        body = dto.body.orEmpty(),
                        targetVersion = dto.tagName
                    )
                    val safeHtmlUrl = dto.htmlUrl.takeIf { GitHubUpdatePolicy.isAllowedHttpsUrl(it) }
                        ?: "https://github.com/${GitHubUpdatePolicy.REPOSITORY_SLUG}/releases/latest"

                    val release = ReleaseUpdateInfo(
                        tagName = dto.tagName,
                        versionName = parsedCandidate.canonicalCore,
                        title = dto.name?.takeIf { it.isNotBlank() } ?: "DroidLink ${dto.tagName}",
                        currentNotes = filteredNotes,
                        htmlUrl = safeHtmlUrl,
                        publishedAt = dto.publishedAt,
                        apkAsset = apkAsset,
                        checksumAsset = checksumAsset
                    )
                    _bannerDismissedForSession.value = false
                    val available = UpdateUiState.UpdateAvailable(release)
                    _uiState.value = available
                    maybePostUpdateNotification(release)
                    available
                }

                403, 429 -> {
                    recordCheckTimestamp(now)
                    val err = UpdateUiState.Error(
                        message = "GitHub API rate limit reached. Please try again later."
                    )
                    _uiState.value = err
                    err
                }

                404 -> {
                    recordCheckTimestamp(now)
                    val upToDate = UpdateUiState.UpToDate(currentVersion, now)
                    _uiState.value = upToDate
                    upToDate
                }

                else -> {
                    val err = UpdateUiState.Error(
                        message = "Update check unavailable right now (HTTP ${response.statusCode})."
                    )
                    _uiState.value = err
                    err
                }
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (se: SecurityRedirectException) {
            onAuditEvent("UPDATE_BLOCKED_UNTRUSTED_HOST", "github_updater", se.message ?: "Blocked untrusted host")
            val err = UpdateUiState.Error("Blocked update response from an untrusted host.")
            _uiState.value = err
            err
        } catch (_: Exception) {
            val err = UpdateUiState.Error(
                message = "Unable to check GitHub Releases. Verify network connection and try again."
            )
            _uiState.value = err
            err
        }
    }

    fun startDownload(release: ReleaseUpdateInfo) {
        if (lanOnlyStrictModeProvider()) {
            _uiState.value = UpdateUiState.PausedByStrictMode()
            return
        }
        activeDownloadJob?.cancel()
        activeDownloadJob = scope.launch {
            downloadAndVerifySync(release)
        }
    }

    suspend fun downloadAndVerifySync(release: ReleaseUpdateInfo): UpdateUiState {
        if (lanOnlyStrictModeProvider()) {
            val paused = UpdateUiState.PausedByStrictMode()
            _uiState.value = paused
            return paused
        }
        val apkAsset = release.apkAsset
        if (apkAsset == null || !GitHubUpdatePolicy.isAllowedHttpsUrl(apkAsset.browserDownloadUrl)) {
            val err = UpdateUiState.Error(
                message = "No trusted Android APK asset was found in release ${release.tagName}.",
                release = release
            )
            _uiState.value = err
            return err
        }

        cleanupStaleUpdates()
        updatesDir.mkdirs()

        val safeName = GitHubUpdatePolicy.sanitizeFileName(apkAsset.name)
        val tmpFile = File(updatesDir, "$safeName.tmp")
        val finalFile = File(updatesDir, safeName)

        return try {
            _uiState.value = UpdateUiState.Downloading(
                release = release,
                progressPct = 0,
                bytesRead = 0L,
                totalBytes = apkAsset.size
            )

            transport.downloadToFile(
                url = apkAsset.browserDownloadUrl,
                userAgent = staticUserAgent,
                destination = tmpFile
            ) { bytesRead, totalBytes ->
                val effectiveTotal = if (totalBytes > 0L) totalBytes else apkAsset.size
                val pct = if (effectiveTotal > 0L) {
                    ((bytesRead * 100L) / effectiveTotal).toInt().coerceIn(0, 100)
                } else {
                    0
                }
                _uiState.value = UpdateUiState.Downloading(
                    release = release,
                    progressPct = pct,
                    bytesRead = bytesRead,
                    totalBytes = effectiveTotal
                )
            }

            _uiState.value = UpdateUiState.Verifying(release)

            val actualSha256 = GitHubUpdatePolicy.computeFileSha256(tmpFile)
            val expectedSha256 = resolveExpectedSha256(release, apkAsset)

            if (expectedSha256 != null) {
                if (!GitHubUpdatePolicy.constantTimeEqualsHex(actualSha256, expectedSha256)) {
                    tmpFile.delete()
                    finalFile.delete()
                    onAuditEvent(
                        "UPDATE_CHECKSUM_MISMATCH",
                        "github_updater",
                        "Deleted ${apkAsset.name} for ${release.tagName}: SHA-256 mismatch (expected=${expectedSha256.take(12)} actual=${actualSha256.take(12)})"
                    )
                    val err = UpdateUiState.Error(
                        message = "SHA-256 integrity verification failed for ${apkAsset.name}. Download deleted.",
                        release = release
                    )
                    _uiState.value = err
                    return err
                }
            }

            if (finalFile.exists()) finalFile.delete()
            if (!tmpFile.renameTo(finalFile)) {
                tmpFile.copyTo(finalFile, overwrite = true)
                tmpFile.delete()
            }

            val verified = expectedSha256 != null
            onAuditEvent(
                if (verified) "UPDATE_DOWNLOAD_VERIFIED" else "UPDATE_DOWNLOAD_UNVERIFIED",
                "github_updater",
                "Prepared ${apkAsset.name} (${release.tagName}) sha256=${actualSha256.take(16)} verified=$verified"
            )
            val ready = UpdateUiState.ReadyToInstall(
                release = release,
                file = finalFile,
                verified = verified,
                sha256Hex = actualSha256
            )
            _uiState.value = ready
            ready
        } catch (ce: CancellationException) {
            tmpFile.delete()
            _uiState.value = UpdateUiState.UpdateAvailable(release)
            throw ce
        } catch (se: SecurityRedirectException) {
            tmpFile.delete()
            onAuditEvent("UPDATE_BLOCKED_UNTRUSTED_HOST", "github_updater", se.message ?: "Untrusted redirect")
            val err = UpdateUiState.Error("Blocked download redirect to an untrusted host.", release)
            _uiState.value = err
            err
        } catch (_: Exception) {
            tmpFile.delete()
            val err = UpdateUiState.Error("Download interrupted. Check connection and try again.", release)
            _uiState.value = err
            err
        }
    }

    private suspend fun resolveExpectedSha256(
        release: ReleaseUpdateInfo,
        apkAsset: GitHubAssetDto
    ): String? {
        GitHubUpdatePolicy.parseAssetDigestSha256(apkAsset.digest)?.let { return it }
        val checksumAsset = release.checksumAsset ?: return null
        if (!GitHubUpdatePolicy.isAllowedHttpsUrl(checksumAsset.browserDownloadUrl)) return null
        val resp = runCatching {
            transport.getText(
                url = checksumAsset.browserDownloadUrl,
                userAgent = staticUserAgent,
                acceptHeader = "text/plain"
            )
        }.getOrNull() ?: return null
        if (resp.statusCode !in 200..299) return null
        return GitHubUpdatePolicy.parseExpectedSha256(resp.body, apkAsset.name)
    }

    fun cancelDownload() {
        activeDownloadJob?.cancel()
        activeDownloadJob = null
        val current = _uiState.value
        if (current is UpdateUiState.Downloading) {
            _uiState.value = UpdateUiState.UpdateAvailable(current.release)
        }
    }

    fun cleanupStaleUpdates() {
        runCatching {
            val dir = updatesDir
            if (dir.exists() && dir.isDirectory) {
                dir.listFiles()?.forEach { file ->
                    if (file.isFile && (file.name.endsWith(".apk") || file.name.endsWith(".tmp"))) {
                        file.delete()
                    }
                }
            }
        }
    }

    fun canRequestPackageInstalls(): Boolean {
        return runCatching { appContext.packageManager.canRequestPackageInstalls() }.getOrDefault(false)
    }

    fun buildUnknownSourcesSettingsIntent(): Intent {
        return Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${appContext.packageName}")
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    fun buildInstallApkIntent(apkFile: File): Intent {
        val contentUri = FileProvider.getUriForFile(
            appContext,
            "${appContext.packageName}.fileprovider",
            apkFile
        )
        return Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(contentUri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }

    fun launchApkInstaller(apkFile: File): Boolean {
        val activeRelease = (_uiState.value as? UpdateUiState.ReadyToInstall)?.release
        if (!apkFile.exists()) {
            _uiState.value = UpdateUiState.Error(
                message = "Downloaded APK file is no longer available. Please download the update again.",
                release = activeRelease
            )
            return false
        }
        return runCatching {
            appContext.startActivity(buildInstallApkIntent(apkFile))
            true
        }.onFailure { err ->
            _uiState.value = UpdateUiState.Error(
                message = "Unable to launch Android package installer: ${err.message ?: "unknown error"}.",
                release = activeRelease
            )
        }.getOrDefault(false)
    }

    private fun recordCheckTimestamp(epochMs: Long) {
        _lastCheckedEpochMs.value = epochMs
        prefs.edit().putLong(KEY_LAST_CHECK_MS, epochMs).apply()
    }

    private fun maybePostUpdateNotification(release: ReleaseUpdateInfo) {
        val lastNotified = prefs.getString(KEY_LAST_NOTIFIED_TAG, null)
        if (lastNotified.equals(release.tagName, ignoreCase = true)) return

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
            if (!granted) return
        }

        runCatching {
            val manager = appContext.getSystemService(NotificationManager::class.java) ?: return
            if (manager.getNotificationChannel(NOTIFICATION_CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    NOTIFICATION_CHANNEL_ID,
                    appContext.getString(R.string.updater_notification_channel_name),
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = appContext.getString(R.string.updater_notification_channel_desc)
                    setShowBadge(false)
                }
                manager.createNotificationChannel(channel)
            }

            val launchIntent = appContext.packageManager.getLaunchIntentForPackage(appContext.packageName)
                ?.apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP) }
            val contentPendingIntent = launchIntent?.let {
                PendingIntent.getActivity(
                    appContext,
                    NOTIFICATION_ID,
                    it,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            }

            val firstLine = release.currentNotes.lineSequence()
                .map { it.trim().trimStart('#', '-', '*', ' ') }
                .firstOrNull { it.isNotEmpty() }
                ?: appContext.getString(R.string.updater_notification_fallback_body, release.tagName)

            val notification = NotificationCompat.Builder(appContext, NOTIFICATION_CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_tile_link)
                .setContentTitle(appContext.getString(R.string.updater_notification_title, release.tagName))
                .setContentText(firstLine)
                .setStyle(NotificationCompat.BigTextStyle().bigText(release.currentNotes.take(400)))
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setAutoCancel(true)
                .apply {
                    if (contentPendingIntent != null) setContentIntent(contentPendingIntent)
                }
                .build()

            NotificationManagerCompat.from(appContext).notify(NOTIFICATION_ID, notification)
            prefs.edit().putString(KEY_LAST_NOTIFIED_TAG, release.tagName).apply()
        }
    }

    companion object {
        private const val PREFS_NAME = "droidlink_github_updater_v31"
        private const val KEY_AUTO_CHECK_ENABLED = "auto_check_enabled"
        private const val KEY_LAST_CHECK_MS = "last_update_check_epoch_ms"
        private const val KEY_SKIPPED_TAG = "skipped_release_tag"
        private const val KEY_LAST_NOTIFIED_TAG = "last_notified_release_tag"
        const val NOTIFICATION_CHANNEL_ID: String = "droidlink_updates"
        const val NOTIFICATION_ID: Int = 47991
    }
}

// =============================================================================
// 5. Jetpack Compose UI (Obsidian-Slate Dark + Alabaster Light M3 Components)
// =============================================================================

@Composable
fun UpdateAvailableOverviewBanner(
    state: UpdateUiState,
    dismissedForSession: Boolean,
    onOpenPreview: (ReleaseUpdateInfo) -> Unit,
    onDismissLater: () -> Unit,
    onInstallReady: (UpdateUiState.ReadyToInstall) -> Unit,
    modifier: Modifier = Modifier
) {
    if (dismissedForSession && state is UpdateUiState.UpdateAvailable) return

    when (state) {
        is UpdateUiState.UpdateAvailable -> {
            val bannerDesc = stringResource(R.string.updater_banner_title, state.release.tagName)
            Surface(
                modifier = modifier
                    .fillMaxWidth()
                    .testTag("updater_overview_banner")
                    .semantics { contentDescription = bannerDesc },
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = Icons.Default.SystemUpdate,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = stringResource(R.string.updater_banner_title, state.release.tagName),
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                        Text(
                            text = stringResource(R.string.updater_banner_subtitle),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                    TextButton(
                        onClick = onDismissLater,
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("updater_banner_later_button")
                    ) {
                        Text(stringResource(R.string.updater_later_cta))
                    }
                    FilledTonalButton(
                        onClick = { onOpenPreview(state.release) },
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("updater_banner_view_button")
                    ) {
                        Text(stringResource(R.string.updater_view_cta))
                    }
                }
            }
        }

        is UpdateUiState.Downloading -> {
            Surface(
                modifier = modifier
                    .fillMaxWidth()
                    .testTag("updater_overview_downloading_banner"),
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.primary)
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = stringResource(R.string.updater_downloading_title, state.release.tagName),
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = "${state.progressPct}%",
                            style = MaterialTheme.typography.labelMedium,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.primary
                        )
                    }
                    LinearProgressIndicator(
                        progress = { (state.progressPct / 100f).coerceIn(0f, 1f) },
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            }
        }

        is UpdateUiState.ReadyToInstall -> {
            Surface(
                modifier = modifier
                    .fillMaxWidth()
                    .testTag("updater_overview_ready_banner"),
                shape = RoundedCornerShape(16.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.secondary)
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 14.dp, vertical = 12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = Icons.Default.InstallMobile,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.secondary
                    )
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = stringResource(R.string.updater_ready_title, state.release.tagName),
                            style = MaterialTheme.typography.titleSmall,
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = if (state.verified) {
                                stringResource(R.string.updater_verified_sha256_badge)
                            } else {
                                stringResource(R.string.updater_unverified_badge)
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                    Button(
                        onClick = { onInstallReady(state) },
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("updater_banner_install_button")
                    ) {
                        Text(stringResource(R.string.updater_install_cta))
                    }
                }
            }
        }

        else -> Unit
    }
}

@Composable
fun GitHubUpdaterSettingsCard(
    context: Context,
    currentVersion: String,
    state: UpdateUiState,
    autoCheckEnabled: Boolean,
    lastCheckedEpochMs: Long,
    canInstallPackages: Boolean,
    onToggleAutoCheck: (Boolean) -> Unit,
    onCheckNow: () -> Unit,
    onOpenReleaseNotes: (ReleaseUpdateInfo) -> Unit,
    onDownloadRelease: (ReleaseUpdateInfo) -> Unit,
    onCancelDownload: () -> Unit,
    onSkipVersion: (String) -> Unit,
    onLater: () -> Unit,
    onRequestInstallPermission: () -> Unit,
    onInstallApk: (UpdateUiState.ReadyToInstall) -> Unit,
    modifier: Modifier = Modifier
) {
    var pendingUnverifiedInstall by remember { mutableStateOf<UpdateUiState.ReadyToInstall?>(null) }
    var showUnknownSourcesDialog by remember { mutableStateOf(false) }

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("github_updater_settings_card"),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Default.SystemUpdate,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary
                )
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = stringResource(R.string.updater_card_title),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        text = stringResource(R.string.updater_card_subtitle, currentVersion),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Surface(
                    shape = RoundedCornerShape(50),
                    color = MaterialTheme.colorScheme.primaryContainer
                ) {
                    Text(
                        text = "v$currentVersion",
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 4.dp),
                        style = MaterialTheme.typography.labelSmall,
                        fontFamily = FontFamily.Monospace,
                        color = MaterialTheme.colorScheme.onPrimaryContainer
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(
                        text = stringResource(R.string.updater_auto_check_title),
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium
                    )
                    Text(
                        text = stringResource(R.string.updater_auto_check_desc),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                Switch(
                    checked = autoCheckEnabled,
                    onCheckedChange = onToggleAutoCheck,
                    modifier = Modifier.testTag("updater_auto_check_switch")
                )
            }

            HorizontalDivider(color = MaterialTheme.colorScheme.outline)

            when (state) {
                is UpdateUiState.PausedByStrictMode -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.Security,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.tertiary
                        )
                        Text(
                            text = state.message,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.testTag("updater_strict_mode_paused_text")
                        )
                    }
                }

                is UpdateUiState.Checking -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Text(
                            text = stringResource(R.string.updater_checking_status),
                            style = MaterialTheme.typography.bodySmall
                        )
                    }
                }

                is UpdateUiState.UpToDate -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.CheckCircle,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.secondary
                        )
                        Text(
                            text = stringResource(R.string.updater_up_to_date_status, state.currentVersion),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.secondary
                        )
                    }
                }

                is UpdateUiState.UpdateAvailable -> {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            text = stringResource(R.string.updater_available_headline, state.release.tagName),
                            style = MaterialTheme.typography.titleSmall,
                            color = MaterialTheme.colorScheme.primary
                        )
                        Text(
                            text = state.release.currentNotes,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 4,
                            overflow = TextOverflow.Ellipsis
                        )
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Button(
                                onClick = { onDownloadRelease(state.release) },
                                modifier = Modifier
                                    .weight(1f)
                                    .heightIn(min = 48.dp)
                                    .testTag("updater_download_button")
                            ) {
                                Icon(Icons.Default.Download, contentDescription = null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text(stringResource(R.string.updater_download_cta))
                            }
                            OutlinedButton(
                                onClick = { onOpenReleaseNotes(state.release) },
                                modifier = Modifier
                                    .heightIn(min = 48.dp)
                                    .testTag("updater_release_notes_button")
                            ) {
                                Text(stringResource(R.string.updater_notes_cta))
                            }
                        }
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.End
                        ) {
                            TextButton(
                                onClick = onLater,
                                modifier = Modifier.heightIn(min = 48.dp)
                            ) {
                                Text(stringResource(R.string.updater_later_cta))
                            }
                            TextButton(
                                onClick = { onSkipVersion(state.release.tagName) },
                                modifier = Modifier
                                    .heightIn(min = 48.dp)
                                    .testTag("updater_skip_version_button")
                            ) {
                                Text(stringResource(R.string.updater_skip_cta))
                            }
                        }
                    }
                }

                is UpdateUiState.Downloading -> {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        val sizeText = if (state.totalBytes > 0L) {
                            "${Formatter.formatShortFileSize(context, state.bytesRead)} / ${Formatter.formatShortFileSize(context, state.totalBytes)}"
                        } else {
                            Formatter.formatShortFileSize(context, state.bytesRead)
                        }
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Text(
                                text = stringResource(R.string.updater_downloading_title, state.release.tagName),
                                style = MaterialTheme.typography.bodySmall,
                                fontWeight = FontWeight.Medium
                            )
                            Text(
                                text = "${state.progressPct}% · $sizeText",
                                style = MaterialTheme.typography.labelSmall,
                                fontFamily = FontFamily.Monospace
                            )
                        }
                        LinearProgressIndicator(
                            progress = { (state.progressPct / 100f).coerceIn(0f, 1f) },
                            modifier = Modifier.fillMaxWidth()
                        )
                        OutlinedButton(
                            onClick = onCancelDownload,
                            modifier = Modifier
                                .heightIn(min = 48.dp)
                                .testTag("updater_cancel_download_button")
                        ) {
                            Text(stringResource(R.string.updater_cancel_cta))
                        }
                    }
                }

                is UpdateUiState.Verifying -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Text(
                            text = stringResource(R.string.updater_verifying_status, state.release.tagName),
                            style = MaterialTheme.typography.bodySmall
                        )
                    }
                }

                is UpdateUiState.ReadyToInstall -> {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Icon(
                                imageVector = if (state.verified) Icons.Default.VerifiedUser else Icons.Default.Warning,
                                contentDescription = null,
                                tint = if (state.verified) MaterialTheme.colorScheme.secondary else MaterialTheme.colorScheme.error
                            )
                            Text(
                                text = if (state.verified) {
                                    stringResource(R.string.updater_verified_ready_desc, state.release.tagName)
                                } else {
                                    stringResource(R.string.updater_unverified_ready_desc, state.release.tagName)
                                },
                                style = MaterialTheme.typography.bodySmall
                            )
                        }
                        Text(
                            text = "SHA-256: ${state.sha256Hex.take(24)}…",
                            style = MaterialTheme.typography.labelSmall,
                            fontFamily = FontFamily.Monospace,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Button(
                            onClick = {
                                if (!canInstallPackages) {
                                    showUnknownSourcesDialog = true
                                } else if (!state.verified) {
                                    pendingUnverifiedInstall = state
                                } else {
                                    onInstallApk(state)
                                }
                            },
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(min = 48.dp)
                                .testTag("updater_install_ready_button")
                        ) {
                            Icon(Icons.Default.InstallMobile, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.width(6.dp))
                            Text(stringResource(R.string.updater_install_cta))
                        }
                    }
                }

                is UpdateUiState.Error -> {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        Icon(
                            imageVector = Icons.Default.ErrorOutline,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.error
                        )
                        Text(
                            text = state.message,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error
                        )
                    }
                }

                UpdateUiState.Idle -> Unit
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                val checkedLabel = if (lastCheckedEpochMs > 0L) {
                    val formatted = remember(lastCheckedEpochMs) {
                        DateFormat.getDateTimeInstance(DateFormat.SHORT, DateFormat.SHORT)
                            .format(Date(lastCheckedEpochMs))
                    }
                    stringResource(R.string.updater_last_checked, formatted)
                } else {
                    stringResource(R.string.updater_never_checked)
                }
                Text(
                    text = checkedLabel,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f)
                )
                FilledTonalButton(
                    onClick = onCheckNow,
                    enabled = state !is UpdateUiState.Checking &&
                        state !is UpdateUiState.Downloading &&
                        state !is UpdateUiState.Verifying &&
                        state !is UpdateUiState.PausedByStrictMode,
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .testTag("updater_check_now_button")
                ) {
                    Icon(Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(stringResource(R.string.updater_check_now_cta))
                }
            }
        }
    }

    if (showUnknownSourcesDialog) {
        AlertDialog(
            onDismissRequest = { showUnknownSourcesDialog = false },
            title = { Text(stringResource(R.string.updater_unknown_sources_title)) },
            text = { Text(stringResource(R.string.updater_unknown_sources_body)) },
            confirmButton = {
                Button(
                    onClick = {
                        showUnknownSourcesDialog = false
                        onRequestInstallPermission()
                    },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(stringResource(R.string.updater_open_settings_cta))
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { showUnknownSourcesDialog = false },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(stringResource(R.string.updater_cancel_cta))
                }
            }
        )
    }

    pendingUnverifiedInstall?.let { readyState ->
        AlertDialog(
            onDismissRequest = { pendingUnverifiedInstall = null },
            title = { Text(stringResource(R.string.updater_unverified_dialog_title)) },
            text = {
                Text(
                    stringResource(
                        R.string.updater_unverified_dialog_body,
                        readyState.release.tagName,
                        readyState.sha256Hex
                    )
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        pendingUnverifiedInstall = null
                        onInstallApk(readyState)
                    },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(stringResource(R.string.updater_install_anyway_cta))
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { pendingUnverifiedInstall = null },
                    modifier = Modifier.heightIn(min = 48.dp)
                ) {
                    Text(stringResource(R.string.updater_cancel_cta))
                }
            }
        )
    }
}

@Composable
fun ReleaseNotesPreviewDialog(
    release: ReleaseUpdateInfo,
    onDownloadAndUpdate: () -> Unit,
    onLater: () -> Unit,
    onSkipVersion: () -> Unit
) {
    AlertDialog(
        onDismissRequest = onLater,
        title = {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = release.title,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold
                )
                Text(
                    text = stringResource(R.string.updater_release_notes_subtitle, release.tagName),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.primary
                )
            }
        },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 320.dp)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Text(
                    text = release.currentNotes,
                    style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.testTag("updater_release_notes_body")
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = stringResource(R.string.updater_zero_telemetry_footer),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        },
        confirmButton = {
            Button(
                onClick = onDownloadAndUpdate,
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .testTag("updater_modal_download_button")
            ) {
                Text(stringResource(R.string.updater_download_cta))
            }
        },
        dismissButton = {
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                TextButton(
                    onClick = onSkipVersion,
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .testTag("updater_modal_skip_button")
                ) {
                    Text(stringResource(R.string.updater_skip_cta))
                }
                TextButton(
                    onClick = onLater,
                    modifier = Modifier
                        .heightIn(min = 48.dp)
                        .testTag("updater_modal_later_button")
                ) {
                    Text(stringResource(R.string.updater_later_cta))
                }
            }
        }
    )
}
