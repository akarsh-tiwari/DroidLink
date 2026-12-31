// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.update.GitHubAppUpdater
import com.droidlink.app.update.GitHubAssetDto
import com.droidlink.app.update.GitHubReleaseDto
import com.droidlink.app.update.GitHubUpdatePolicy
import com.droidlink.app.update.HttpTextResponse
import com.droidlink.app.update.OkHttpUpdateTransport
import com.droidlink.app.update.ReleaseUpdateInfo
import com.droidlink.app.update.SecurityRedirectException
import com.droidlink.app.update.UpdateHttpTransport
import com.droidlink.app.update.UpdateUiState
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicInteger

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class GitHubAppUpdaterTest {

    private lateinit var context: Context
    private lateinit var tempUpdatesDir: File

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        context.getSharedPreferences("droidlink_github_updater_v31", Context.MODE_PRIVATE)
            .edit()
            .clear()
            .commit()
        tempUpdatesDir = File(context.cacheDir, "updater_test_${System.nanoTime()}").apply {
            mkdirs()
        }
    }

    @After
    fun tearDown() {
        tempUpdatesDir.deleteRecursively()
    }

    private class FakeUpdateTransport(
        private val onGetText: (url: String, userAgent: String, acceptHeader: String) -> HttpTextResponse = { _, _, _ ->
            HttpTextResponse(404, "{}")
        },
        private val onDownload: (url: String, userAgent: String, destination: File, onProgress: (Long, Long) -> Unit) -> Unit = { _, _, dest, onProgress ->
            val bytes = "fake-apk-payload".toByteArray()
            dest.parentFile?.mkdirs()
            dest.writeBytes(bytes)
            onProgress(bytes.size.toLong(), bytes.size.toLong())
        }
    ) : UpdateHttpTransport {
        val getTextCalls = AtomicInteger(0)
        val downloadCalls = AtomicInteger(0)
        val seenUrls = mutableListOf<String>()
        val seenUserAgents = mutableListOf<String>()
        val seenAcceptHeaders = mutableListOf<String>()

        override suspend fun getText(
            url: String,
            userAgent: String,
            acceptHeader: String
        ): HttpTextResponse {
            getTextCalls.incrementAndGet()
            seenUrls.add(url)
            seenUserAgents.add(userAgent)
            seenAcceptHeaders.add(acceptHeader)
            return onGetText(url, userAgent, acceptHeader)
        }

        override suspend fun downloadToFile(
            url: String,
            userAgent: String,
            destination: File,
            onProgress: (bytesRead: Long, totalBytes: Long) -> Unit
        ) {
            downloadCalls.incrementAndGet()
            seenUrls.add(url)
            seenUserAgents.add(userAgent)
            onDownload(url, userAgent, destination, onProgress)
        }
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it) }
    }

    // =========================================================================
    // 1. SemVer Comparison & Pre-release/Draft Filtering
    // =========================================================================

    @Test
    fun semVerComparison_handlesMultiDigitMinorAndVPrefix() {
        assertTrue(GitHubUpdatePolicy.isNewerVersion("v3.10.0", "v3.2.0"))
        assertTrue(GitHubUpdatePolicy.isNewerVersion("3.10.0", "3.2.9"))
        assertFalse(GitHubUpdatePolicy.isNewerVersion("v3.1.0", "3.1.0"))
        assertFalse(GitHubUpdatePolicy.isNewerVersion("3.1.0", "v3.1.0"))
        assertFalse(GitHubUpdatePolicy.isNewerVersion("v3.0.9", "3.1.0"))
        assertEquals(
            GitHubUpdatePolicy.parseSemVer("v3.1.0"),
            GitHubUpdatePolicy.parseSemVer("3.1.0+310")
        )
        assertTrue(GitHubUpdatePolicy.isNewerVersion("3.2.0", "3.2.0-rc1"))
        assertNull(GitHubUpdatePolicy.parseSemVer("not-a-version"))
    }

    @Test
    fun checkForUpdates_ignoresDraftAndPrerelease() = runBlocking {
        val draftJson = """
            {
              "tag_name": "v3.2.0",
              "name": "DroidLink v3.2.0",
              "draft": true,
              "prerelease": false,
              "html_url": "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
              "assets": []
            }
        """.trimIndent()
        val prereleaseJson = """
            {
              "tag_name": "v3.2.0",
              "name": "DroidLink v3.2.0 Beta",
              "draft": false,
              "prerelease": true,
              "html_url": "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
              "assets": []
            }
        """.trimIndent()

        var payload = draftJson
        val transport = FakeUpdateTransport(onGetText = { _, _, _ -> HttpTextResponse(200, payload) })
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { false },
            transport = transport,
            clockMs = { 1_700_000_000_000L },
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        val draftState = updater.checkForUpdatesSync(manual = true)
        assertTrue(draftState is UpdateUiState.UpToDate)

        payload = prereleaseJson
        val preState = updater.checkForUpdatesSync(manual = true)
        assertTrue(preState is UpdateUiState.UpToDate)
    }

    // =========================================================================
    // 2. HTTPS Host Allowlist & Redirect Blocking
    // =========================================================================

    @Test
    fun httpsHostAllowlist_acceptsOnlyGitHubHostsAndRejectsHttpOrUntrusted() {
        assertTrue(
            GitHubUpdatePolicy.isAllowedHttpsUrl(
                "https://api.github.com/repos/akarsh-tiwari/droidlink/releases/latest"
            )
        )
        assertTrue(
            GitHubUpdatePolicy.isAllowedHttpsUrl(
                "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-release.apk"
            )
        )
        assertTrue(
            GitHubUpdatePolicy.isAllowedHttpsUrl(
                "https://objects.githubusercontent.com/github-production-release-asset-2e65be/app.apk"
            )
        )
        assertTrue(
            GitHubUpdatePolicy.isAllowedHttpsUrl(
                "https://release-assets.githubusercontent.com/github-production-release-asset-2e65be/DroidLink-release.apk?sig=abc"
            )
        )
        assertTrue(
            GitHubUpdatePolicy.isAllowedHttpsUrl(
                "https://github-releases.githubusercontent.com/123456/DroidLink-release.apk"
            )
        )
        assertFalse(GitHubUpdatePolicy.isAllowedHttpsUrl("http://github.com/akarsh-tiwari/droidlink"))
        assertFalse(GitHubUpdatePolicy.isAllowedHttpsUrl("http://release-assets.githubusercontent.com/DroidLink.apk"))
        assertFalse(GitHubUpdatePolicy.isAllowedHttpsUrl("https://evil.com/DroidLink.apk"))
        assertFalse(GitHubUpdatePolicy.isAllowedHttpsUrl("https://github.com.evil.com/release.apk"))
        assertFalse(GitHubUpdatePolicy.isAllowedHttpsUrl("https://release-assets.githubusercontent.com.evil.com/release.apk"))
        assertFalse(GitHubUpdatePolicy.isAllowedHttpsUrl("https://user:pass@github.com/release.apk"))
        assertFalse(GitHubUpdatePolicy.isAllowedHttpsUrl("https://user:pass@release-assets.githubusercontent.com/release.apk"))
        assertFalse(GitHubUpdatePolicy.isAllowedHttpsUrl(""))
    }

    @Test
    fun okHttpUpdateTransport_allowsRedirectToReleaseAssetsAndBlocksEvilOrHttpRedirect() = runBlocking {
        val allowedPayload = "droidlink-redirected-apk-bytes".toByteArray()
        val seenHops = mutableListOf<String>()
        val allowClient = OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .addInterceptor { chain ->
                val req = chain.request()
                val url = req.url.toString()
                seenHops.add(url)
                if (url.startsWith("https://github.com/")) {
                    Response.Builder()
                        .request(req)
                        .protocol(Protocol.HTTP_1_1)
                        .code(302)
                        .message("Found")
                        .header(
                            "Location",
                            "https://release-assets.githubusercontent.com/github-production-release-asset/DroidLink.apk?token=ok"
                        )
                        .body("".toResponseBody("text/plain".toMediaType()))
                        .build()
                } else {
                    Response.Builder()
                        .request(req)
                        .protocol(Protocol.HTTP_1_1)
                        .code(200)
                        .message("OK")
                        .body(allowedPayload.toResponseBody("application/octet-stream".toMediaType()))
                        .build()
                }
            }
            .build()

        val dest = File(tempUpdatesDir, "redirected.apk")
        OkHttpUpdateTransport(client = allowClient).downloadToFile(
            url = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink.apk",
            userAgent = "DroidLink/3.1.0",
            destination = dest
        ) { _, _ -> }

        assertEquals(2, seenHops.size)
        assertTrue(seenHops[1].startsWith("https://release-assets.githubusercontent.com/"))
        assertEquals(allowedPayload.decodeToString(), dest.readText())

        // Untrusted redirect host must throw SecurityRedirectException
        val evilClient = OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .addInterceptor { chain ->
                val req = chain.request()
                Response.Builder()
                    .request(req)
                    .protocol(Protocol.HTTP_1_1)
                    .code(302)
                    .message("Found")
                    .header("Location", "https://evil.example/DroidLink.apk")
                    .body("".toResponseBody("text/plain".toMediaType()))
                    .build()
            }
            .build()
        var blockedEvil = false
        try {
            OkHttpUpdateTransport(client = evilClient).downloadToFile(
                url = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink.apk",
                userAgent = "DroidLink/3.1.0",
                destination = File(tempUpdatesDir, "evil.apk")
            ) { _, _ -> }
        } catch (_: SecurityRedirectException) {
            blockedEvil = true
        }
        assertTrue("Redirect to untrusted host must throw SecurityRedirectException", blockedEvil)

        // Plain HTTP redirect to an otherwise allowlisted host must also be blocked
        val httpClient = OkHttpClient.Builder()
            .followRedirects(false)
            .followSslRedirects(false)
            .addInterceptor { chain ->
                val req = chain.request()
                Response.Builder()
                    .request(req)
                    .protocol(Protocol.HTTP_1_1)
                    .code(302)
                    .message("Found")
                    .header("Location", "http://release-assets.githubusercontent.com/DroidLink.apk")
                    .body("".toResponseBody("text/plain".toMediaType()))
                    .build()
            }
            .build()
        var blockedHttp = false
        try {
            OkHttpUpdateTransport(client = httpClient).downloadToFile(
                url = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink.apk",
                userAgent = "DroidLink/3.1.0",
                destination = File(tempUpdatesDir, "http.apk")
            ) { _, _ -> }
        } catch (_: SecurityRedirectException) {
            blockedHttp = true
        }
        assertTrue("Redirect to plain HTTP must throw SecurityRedirectException", blockedHttp)
    }

    @Test
    fun untrustedRedirect_recordsAuditEventAndFailsSafely() = runBlocking {
        val auditEvents = mutableListOf<Triple<String, String, String>>()
        val transport = FakeUpdateTransport(
            onGetText = { _, _, _ -> throw SecurityRedirectException("Blocked untrusted redirect host") }
        )
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { false },
            onAuditEvent = { type, actor, details -> auditEvents.add(Triple(type, actor, details)) },
            transport = transport,
            clockMs = { 1_700_000_000_000L },
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        val state = updater.checkForUpdatesSync(manual = true)
        assertTrue(state is UpdateUiState.Error)
        assertTrue(auditEvents.any { it.first == "UPDATE_BLOCKED_UNTRUSTED_HOST" })
    }

    // =========================================================================
    // 3. APK Asset Selection & Partial JSON Parsing Resilience
    // =========================================================================

    @Test
    fun selectAndroidApkAsset_prefersReleaseUniversalOrArm64AndIgnoresDebugUnsignedChecksums() {
        val assets = listOf(
            GitHubAssetDto(
                name = "app-debug.apk",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/app-debug.apk"
            ),
            GitHubAssetDto(
                name = "app-release-unsigned.apk",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/app-release-unsigned.apk"
            ),
            GitHubAssetDto(
                name = "DroidLink-v3.2.0-universal-release.apk.sha256",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-universal-release.apk.sha256"
            ),
            GitHubAssetDto(
                name = "DroidLink-v3.2.0-x86-release.apk",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-x86-release.apk"
            ),
            GitHubAssetDto(
                name = "DroidLink-v3.2.0-universal-release.apk",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-universal-release.apk"
            ),
            GitHubAssetDto(
                name = "DroidLink-evil-release.apk",
                browserDownloadUrl = "https://evil.example/DroidLink-evil-release.apk"
            )
        )

        val picked = GitHubUpdatePolicy.selectAndroidApkAsset(assets, preferredAbis = listOf("arm64-v8a"))
        assertNotNull(picked)
        assertEquals("DroidLink-v3.2.0-universal-release.apk", picked?.name)

        val checksum = GitHubUpdatePolicy.selectChecksumAsset(assets, targetApkName = picked?.name)
        assertEquals("DroidLink-v3.2.0-universal-release.apk.sha256", checksum?.name)
    }

    @Test
    fun partialJsonDecoding_ignoresUnknownFieldsAndHandlesMissingOptionals() {
        val raw = """
            {
              "tag_name": "v3.2.0",
              "unknown_github_field": 12345,
              "assets": [
                {
                  "name": "DroidLink-release.apk",
                  "browser_download_url": "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-release.apk",
                  "uploader": { "login": "actions" }
                }
              ]
            }
        """.trimIndent()
        val dto = GitHubUpdatePolicy.json.decodeFromString(GitHubReleaseDto.serializer(), raw)
        assertEquals("v3.2.0", dto.tagName)
        assertFalse(dto.draft)
        assertFalse(dto.prerelease)
        assertEquals(1, dto.assets.size)
        assertEquals("DroidLink-release.apk", dto.assets[0].name)
    }

    // =========================================================================
    // 4. SHA-256 Verification (Match, Asset Digest, Mismatch Deletion + Audit, Unverified)
    // =========================================================================

    @Test
    fun downloadAndVerify_matchingSha256SumsProducesVerifiedReadyToInstall() = runBlocking {
        val apkBytes = "droidlink-v3.2.0-verified-apk-binary".toByteArray()
        val expectedHash = sha256Hex(apkBytes)
        val release = ReleaseUpdateInfo(
            tagName = "v3.2.0",
            versionName = "3.2.0",
            title = "DroidLink v3.2.0",
            currentNotes = "- Faster USB sync",
            htmlUrl = "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
            publishedAt = "2026-06-01T00:00:00Z",
            apkAsset = GitHubAssetDto(
                name = "DroidLink-v3.2.0-release.apk",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-release.apk",
                size = apkBytes.size.toLong()
            ),
            checksumAsset = GitHubAssetDto(
                name = "SHA256SUMS.txt",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/SHA256SUMS.txt"
            )
        )

        val transport = FakeUpdateTransport(
            onGetText = { _, _, _ ->
                HttpTextResponse(200, "$expectedHash  DroidLink-v3.2.0-release.apk\n")
            },
            onDownload = { _, _, dest, onProgress ->
                dest.writeBytes(apkBytes)
                onProgress(apkBytes.size.toLong(), apkBytes.size.toLong())
            }
        )
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { false },
            transport = transport,
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        val result = updater.downloadAndVerifySync(release)
        assertTrue(result is UpdateUiState.ReadyToInstall)
        val ready = result as UpdateUiState.ReadyToInstall
        assertTrue(ready.verified)
        assertEquals(expectedHash, ready.sha256Hex)
        assertTrue(ready.file.exists())
    }

    @Test
    fun downloadAndVerify_matchingAssetDigestProducesVerifiedWithoutExtraChecksumFile() = runBlocking {
        val apkBytes = "droidlink-v3.2.0-digest-apk".toByteArray()
        val expectedHash = sha256Hex(apkBytes)
        val release = ReleaseUpdateInfo(
            tagName = "v3.2.0",
            versionName = "3.2.0",
            title = "DroidLink v3.2.0",
            currentNotes = "- Inline digest check",
            htmlUrl = "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
            publishedAt = null,
            apkAsset = GitHubAssetDto(
                name = "DroidLink-v3.2.0-release.apk",
                browserDownloadUrl = "https://objects.githubusercontent.com/DroidLink-v3.2.0-release.apk",
                size = apkBytes.size.toLong(),
                digest = "sha256:$expectedHash"
            ),
            checksumAsset = null
        )

        val transport = FakeUpdateTransport(
            onDownload = { _, _, dest, onProgress ->
                dest.writeBytes(apkBytes)
                onProgress(apkBytes.size.toLong(), apkBytes.size.toLong())
            }
        )
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { false },
            transport = transport,
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        val result = updater.downloadAndVerifySync(release)
        assertTrue(result is UpdateUiState.ReadyToInstall)
        assertTrue((result as UpdateUiState.ReadyToInstall).verified)
        assertEquals(0, transport.getTextCalls.get())
    }

    @Test
    fun downloadAndVerify_sha256MismatchDeletesTempFileAbortsInstallAndLogsSecurityAudit() = runBlocking {
        val apkBytes = "tampered-apk-payload".toByteArray()
        val wrongHash = "0".repeat(64)
        val auditEvents = mutableListOf<Triple<String, String, String>>()
        val release = ReleaseUpdateInfo(
            tagName = "v3.2.0",
            versionName = "3.2.0",
            title = "DroidLink v3.2.0",
            currentNotes = "- Release notes",
            htmlUrl = "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
            publishedAt = null,
            apkAsset = GitHubAssetDto(
                name = "DroidLink-v3.2.0-release.apk",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-release.apk",
                size = apkBytes.size.toLong()
            ),
            checksumAsset = GitHubAssetDto(
                name = "SHA256SUMS.txt",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/SHA256SUMS.txt"
            )
        )

        val transport = FakeUpdateTransport(
            onGetText = { _, _, _ ->
                HttpTextResponse(200, "$wrongHash  DroidLink-v3.2.0-release.apk\n")
            },
            onDownload = { _, _, dest, onProgress ->
                dest.writeBytes(apkBytes)
                onProgress(apkBytes.size.toLong(), apkBytes.size.toLong())
            }
        )
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { false },
            onAuditEvent = { type, actor, details -> auditEvents.add(Triple(type, actor, details)) },
            transport = transport,
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        val result = updater.downloadAndVerifySync(release)
        assertTrue(result is UpdateUiState.Error)
        assertTrue((result as UpdateUiState.Error).message.contains("SHA-256"))
        assertEquals(0, tempUpdatesDir.listFiles()?.size ?: 0)
        assertTrue(auditEvents.any { it.first == "UPDATE_CHECKSUM_MISMATCH" })
    }

    @Test
    fun downloadAndVerify_missingChecksumMarksReadyToInstallAsUnverified() = runBlocking {
        val apkBytes = "unverified-apk-binary".toByteArray()
        val release = ReleaseUpdateInfo(
            tagName = "v3.2.0",
            versionName = "3.2.0",
            title = "DroidLink v3.2.0",
            currentNotes = "- Notes",
            htmlUrl = "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
            publishedAt = null,
            apkAsset = GitHubAssetDto(
                name = "DroidLink-v3.2.0-release.apk",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-release.apk",
                size = apkBytes.size.toLong()
            ),
            checksumAsset = null
        )

        val transport = FakeUpdateTransport(
            onDownload = { _, _, dest, onProgress ->
                dest.writeBytes(apkBytes)
                onProgress(apkBytes.size.toLong(), apkBytes.size.toLong())
            }
        )
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { false },
            transport = transport,
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        val result = updater.downloadAndVerifySync(release)
        assertTrue(result is UpdateUiState.ReadyToInstall)
        assertFalse((result as UpdateUiState.ReadyToInstall).verified)
    }

    // =========================================================================
    // 5. LAN-Only Strict Mode Gating
    // =========================================================================

    @Test
    fun strictModeEnabled_blocksAutoCheckManualCheckAndDownloadWithZeroNetworkCalls() = runBlocking {
        var strictMode = true
        val transport = FakeUpdateTransport()
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { strictMode },
            transport = transport,
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        val autoResult = updater.checkForUpdatesSync(manual = false)
        assertTrue(autoResult is UpdateUiState.PausedByStrictMode)
        assertEquals(
            GitHubUpdatePolicy.STRICT_MODE_PAUSED_MESSAGE,
            (autoResult as UpdateUiState.PausedByStrictMode).message
        )

        val manualResult = updater.checkForUpdatesSync(manual = true)
        assertTrue(manualResult is UpdateUiState.PausedByStrictMode)

        val dummyRelease = ReleaseUpdateInfo(
            tagName = "v3.2.0",
            versionName = "3.2.0",
            title = "DroidLink v3.2.0",
            currentNotes = "- Test",
            htmlUrl = "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
            publishedAt = null,
            apkAsset = GitHubAssetDto(
                name = "DroidLink.apk",
                browserDownloadUrl = "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink.apk"
            ),
            checksumAsset = null
        )
        val downloadResult = updater.downloadAndVerifySync(dummyRelease)
        assertTrue(downloadResult is UpdateUiState.PausedByStrictMode)
        assertEquals(0, transport.getTextCalls.get())
        assertEquals(0, transport.downloadCalls.get())

        strictMode = false
        updater.onStrictModeChanged(false)
        assertEquals(UpdateUiState.Idle, updater.uiState.value)
    }

    // =========================================================================
    // 6. 24-Hour Throttle, Skipped Tag Suppression, Rate Limit & Headers
    // =========================================================================

    @Test
    fun throttle24hAndSkippedTagSuppression_behavesDifferentlyForAutoVsManualChecks() = runBlocking {
        var nowMs = 1_700_000_000_000L
        val releaseJson = """
            {
              "tag_name": "v3.2.0",
              "name": "DroidLink v3.2.0",
              "body": "## v3.2.0\n- New Continuity Handoff\n\n## v3.1.0\n- Older note",
              "draft": false,
              "prerelease": false,
              "html_url": "https://github.com/akarsh-tiwari/droidlink/releases/tag/v3.2.0",
              "assets": [
                {
                  "name": "DroidLink-v3.2.0-release.apk",
                  "browser_download_url": "https://github.com/akarsh-tiwari/droidlink/releases/download/v3.2.0/DroidLink-v3.2.0-release.apk",
                  "size": 1024
                }
              ]
            }
        """.trimIndent()

        val transport = FakeUpdateTransport(
            onGetText = { _, _, _ -> HttpTextResponse(200, releaseJson) }
        )
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { false },
            transport = transport,
            clockMs = { nowMs },
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        // First auto check hits /releases/latest with static User-Agent + Accept
        val first = updater.checkForUpdatesSync(manual = false)
        assertTrue(first is UpdateUiState.UpdateAvailable)
        assertEquals(1, transport.getTextCalls.get())
        assertEquals(GitHubUpdatePolicy.LATEST_RELEASE_URL, transport.seenUrls.last())
        assertEquals("DroidLink/3.1.0", transport.seenUserAgents.last())
        assertEquals("application/vnd.github+json", transport.seenAcceptHeaders.last())

        // Second auto check within 24h is throttled (no network call)
        nowMs += 60_000L
        updater.checkForUpdatesSync(manual = false)
        assertEquals(1, transport.getTextCalls.get())

        // Skip v3.2.0 -> after 24h, auto check suppresses v3.2.0
        updater.skipVersion("v3.2.0")
        nowMs += GitHubUpdatePolicy.CHECK_THROTTLE_MS + 1_000L
        val afterSkipAuto = updater.checkForUpdatesSync(manual = false)
        assertTrue(afterSkipAuto is UpdateUiState.UpToDate)
        assertEquals(2, transport.getTextCalls.get())

        // Manual check bypasses both 24h throttle and skippedReleaseTag suppression
        val afterSkipManual = updater.checkForUpdatesSync(manual = true)
        assertTrue(afterSkipManual is UpdateUiState.UpdateAvailable)
        assertEquals(3, transport.getTextCalls.get())
    }

    @Test
    fun rateLimitAndOfflineErrors_handledGracefully() = runBlocking {
        var mode = 403
        val transport = FakeUpdateTransport(
            onGetText = { _, _, _ ->
                when (mode) {
                    403 -> HttpTextResponse(403, """{"message":"API rate limit exceeded"}""")
                    429 -> HttpTextResponse(429, """{"message":"Too many requests"}""")
                    else -> throw IOException("No network")
                }
            }
        )
        val updater = GitHubAppUpdater(
            context = context,
            currentVersion = "3.1.0",
            lanOnlyStrictModeProvider = { false },
            transport = transport,
            clockMs = { 1_700_000_000_000L },
            ioDispatcher = Dispatchers.Unconfined,
            updatesDirOverride = tempUpdatesDir
        )

        val err403 = updater.checkForUpdatesSync(manual = true)
        assertTrue(err403 is UpdateUiState.Error)
        assertTrue((err403 as UpdateUiState.Error).message.contains("rate limit", ignoreCase = true))

        mode = 429
        val err429 = updater.checkForUpdatesSync(manual = true)
        assertTrue(err429 is UpdateUiState.Error)
        assertTrue((err429 as UpdateUiState.Error).message.contains("rate limit", ignoreCase = true))

        mode = 0
        val errOffline = updater.checkForUpdatesSync(manual = true)
        assertTrue(errOffline is UpdateUiState.Error)
    }

    // =========================================================================
    // 7. Current-Version-Only Release Notes Filter
    // =========================================================================

    @Test
    fun extractCurrentReleaseNotes_stripsOlderVersionSectionsAndProvidesCleanFallback() {
        val mixedBody = """
            ## v3.2.0 — Continuity Turbo
            - Zero-latency clipboard image sync
            - Verified in-app GitHub release updater

            ## v3.1.0
            - Old feature from 3.1.0 that must never be shown

            ### Previous Updates
            - v3.0.0 legacy release
        """.trimIndent()

        val filtered = GitHubUpdatePolicy.extractCurrentReleaseNotes(mixedBody, "v3.2.0")
        assertTrue(filtered.contains("Zero-latency clipboard image sync"))
        assertTrue(filtered.contains("Verified in-app GitHub release updater"))
        assertFalse(filtered.contains("Old feature from 3.1.0"))
        assertFalse(filtered.contains("v3.0.0 legacy release"))

        val dividerBody = """
            - Improved USB-C throughput
            - Fixed dark mode contrast

            ---
            **v3.0.1**
            - Prior hotfix
        """.trimIndent()
        val dividerFiltered = GitHubUpdatePolicy.extractCurrentReleaseNotes(dividerBody, "v3.2.0")
        assertTrue(dividerFiltered.contains("Improved USB-C throughput"))
        assertFalse(dividerFiltered.contains("Prior hotfix"))

        val emptyFallback = GitHubUpdatePolicy.extractCurrentReleaseNotes("   ", "v3.2.0")
        assertEquals("No release notes published for v3.2.0.", emptyFallback)

        val onlyOldHistory = """
            ## v3.0.0
            - Ancient changelog entry
        """.trimIndent()
        val oldOnlyFallback = GitHubUpdatePolicy.extractCurrentReleaseNotes(onlyOldHistory, "v3.2.0")
        assertEquals("No release notes published for v3.2.0.", oldOnlyFallback)
    }
}
