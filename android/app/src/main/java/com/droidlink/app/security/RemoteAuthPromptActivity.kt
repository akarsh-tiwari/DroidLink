// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.security

import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Bundle
import android.os.CancellationSignal
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.Fingerprint
import androidx.compose.material.icons.filled.Key
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Terminal
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import com.macconnect.app.ui.ContinuityTokens
import com.macconnect.app.ui.MacConnectTheme
import kotlinx.coroutines.delay
import java.security.Signature
import kotlin.math.ceil

/**
 * `[FEAT-8]` Biometric Approval Prompt Activity for macOS `sudo` & SSH requests.
 * Displays Mac hostname, user, request type (`sudo` / `SSH`), exact command/key summary,
 * live 30-second countdown bar, and gates ECDSA P-256 signing behind Android `BiometricPrompt`.
 */
class RemoteAuthPromptActivity : ComponentActivity() {

    private var activeCancellationSignal: CancellationSignal? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val handler = MacConnectApplication.repository(this).v2Bridge.remoteAuth

        setContent {
            MacConnectTheme {
                val pending by handler.activeChallenge.collectAsState()
                var errorMessage by remember { mutableStateOf<String?>(null) }
                var isAuthenticating by remember { mutableStateOf(false) }

                BackHandler {
                    pending?.let { p ->
                        handler.denyAsync(p.challenge.challengeId, reason = "Dismissed on Android") {
                            runOnUiThread { finish() }
                        }
                    } ?: finish()
                }

                RemoteAuthPromptScreen(
                    pending = pending,
                    isAuthenticating = isAuthenticating,
                    errorMessage = errorMessage,
                    onApprove = { active ->
                        if (isAuthenticating) return@RemoteAuthPromptScreen
                        isAuthenticating = true
                        errorMessage = null
                        triggerBiometricApproval(
                            handler = handler,
                            pending = active,
                            onDone = {
                                runOnUiThread {
                                    isAuthenticating = false
                                    finish()
                                }
                            },
                            onError = { msg ->
                                runOnUiThread {
                                    isAuthenticating = false
                                    errorMessage = msg
                                }
                            }
                        )
                    },
                    onDeny = { active ->
                        activeCancellationSignal?.cancel()
                        handler.denyAsync(active.challenge.challengeId, reason = "Denied by user") {
                            runOnUiThread { finish() }
                        }
                    },
                    onExpired = { active ->
                        activeCancellationSignal?.cancel()
                        handler.denyAsync(
                            active.challenge.challengeId,
                            reason = "Approval window expired (30s)",
                            expired = true
                        ) {
                            runOnUiThread { finish() }
                        }
                    },
                    onCloseEmpty = { finish() }
                )
            }
        }
    }

    override fun onDestroy() {
        activeCancellationSignal?.cancel()
        super.onDestroy()
    }

    private fun triggerBiometricApproval(
        handler: RemoteAuthChallengeHandler,
        pending: PendingRemoteAuthChallenge,
        onDone: () -> Unit,
        onError: (String) -> Unit
    ) {
        val biometricManager = getSystemService(BiometricManager::class.java)
        val strongAvailable = biometricManager?.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
            BiometricManager.BIOMETRIC_SUCCESS
        val fallbackAvailable = biometricManager?.canAuthenticate(
            BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
        ) == BiometricManager.BIOMETRIC_SUCCESS

        if (!strongAvailable && !fallbackAvailable) {
            onError(getString(R.string.remote_auth_biometric_unavailable))
            return
        }

        val executor = ContextCompat.getMainExecutor(this)
        val cancelSignal = CancellationSignal()
        activeCancellationSignal = cancelSignal

        val promptBuilder = BiometricPrompt.Builder(this)
            .setTitle(pending.challenge.promptTitle)
            .setSubtitle("${pending.challenge.hostName} · ${pending.challenge.userName}")
            .setDescription(pending.challenge.commandSummary.take(180))

        val methodTag: String
        val cryptoSignature: Signature? = if (strongAvailable) {
            promptBuilder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                .setNegativeButton(getString(R.string.remote_auth_cancel), executor) { _, _ ->
                    onError(getString(R.string.remote_auth_canceled))
                }
            val prepared = handler.createPreparedSignatureForBiometric()
            methodTag = if (prepared != null) "biometric_strong_crypto" else "biometric_strong"
            prepared
        } else {
            promptBuilder.setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
            )
            methodTag = "device_credential"
            null
        }

        val prompt = promptBuilder.build()
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                val signedObj = result?.cryptoObject?.signature
                handler.approveAsync(
                    challengeId = pending.challenge.challengeId,
                    biometricMethod = methodTag,
                    authenticatedSignature = signedObj
                ) {
                    onDone()
                }
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                onError(errString?.toString() ?: getString(R.string.remote_auth_canceled))
            }

            override fun onAuthenticationFailed() {
                onError(getString(R.string.remote_auth_retry))
            }
        }

        if (cryptoSignature != null && strongAvailable) {
            runCatching {
                prompt.authenticate(BiometricPrompt.CryptoObject(cryptoSignature), cancelSignal, executor, callback)
            }.onFailure {
                // Some OEM Android Keystore TLS keys disallow CryptoObject binding without userAuthRequired;
                // fall back cleanly to BIOMETRIC_STRONG gating before signing with the hardware-backed key.
                prompt.authenticate(cancelSignal, executor, callback)
            }
        } else {
            prompt.authenticate(cancelSignal, executor, callback)
        }
    }

    companion object {
        const val EXTRA_CHALLENGE_ID = "com.droidlink.app.extra.REMOTE_AUTH_CHALLENGE_ID"
    }
}

@Composable
private fun RemoteAuthPromptScreen(
    pending: PendingRemoteAuthChallenge?,
    isAuthenticating: Boolean,
    errorMessage: String?,
    onApprove: (PendingRemoteAuthChallenge) -> Unit,
    onDeny: (PendingRemoteAuthChallenge) -> Unit,
    onExpired: (PendingRemoteAuthChallenge) -> Unit,
    onCloseEmpty: () -> Unit
) {
    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background
    ) {
        Box(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding()
                .padding(horizontal = 20.dp, vertical = 24.dp),
            contentAlignment = Alignment.Center
        ) {
            if (pending == null) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    Text(
                        text = stringResource(R.string.remote_auth_no_active_request),
                        style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onBackground
                    )
                    OutlinedButton(
                        onClick = onCloseEmpty,
                        modifier = Modifier
                            .heightIn(min = 48.dp)
                            .testTag("remote_auth_close_button")
                    ) {
                        Text(stringResource(R.string.remote_auth_close))
                    }
                }
                return@Box
            }

            val challenge = pending.challenge
            val totalMs = RemoteAuthCanonicalSigner.CHALLENGE_LIFETIME_MS
            var remainingMs by remember(challenge.challengeId) {
                mutableLongStateOf((challenge.expiresAtMs - System.currentTimeMillis()).coerceAtLeast(0L))
            }

            LaunchedEffect(challenge.challengeId) {
                while (true) {
                    val left = (challenge.expiresAtMs - System.currentTimeMillis()).coerceAtLeast(0L)
                    remainingMs = left
                    if (left <= 0L) {
                        onExpired(pending)
                        break
                    }
                    delay(200L)
                }
            }

            val progress = (remainingMs.toFloat() / totalMs.toFloat()).coerceIn(0f, 1f)
            val remainingSeconds = ceil(remainingMs / 1000.0).toInt().coerceAtLeast(0)
            val isSudo = challenge.kind.equals("sudo", ignoreCase = true)
            val accentColor = if (isSudo) ContinuityTokens.AmberWarn else ContinuityTokens.SkyHighlight

            Surface(
                modifier = Modifier
                    .fillMaxWidth()
                    .widthIn(max = 520.dp)
                    .testTag("remote_auth_approval_card"),
                shape = RoundedCornerShape(24.dp),
                color = MaterialTheme.colorScheme.surfaceContainer,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Column(
                    modifier = Modifier.padding(24.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp)
                ) {
                    // Header with request-type badge & countdown pill
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(44.dp)
                                    .clip(CircleShape)
                                    .background(accentColor.copy(alpha = 0.16f)),
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(
                                    imageVector = if (isSudo) Icons.Default.Terminal else Icons.Default.Key,
                                    contentDescription = if (isSudo) {
                                        stringResource(R.string.remote_auth_kind_sudo)
                                    } else {
                                        stringResource(R.string.remote_auth_kind_ssh)
                                    },
                                    tint = accentColor,
                                    modifier = Modifier.size(22.dp)
                                )
                            }
                            Column {
                                Text(
                                    text = if (isSudo) {
                                        stringResource(R.string.remote_auth_kind_sudo)
                                    } else {
                                        stringResource(R.string.remote_auth_kind_ssh)
                                    },
                                    style = MaterialTheme.typography.labelMedium,
                                    color = accentColor,
                                    fontWeight = FontWeight.Bold
                                )
                                Text(
                                    text = challenge.promptTitle,
                                    style = MaterialTheme.typography.titleMedium,
                                    color = MaterialTheme.colorScheme.onSurface
                                )
                            }
                        }

                        Surface(
                            shape = RoundedCornerShape(999.dp),
                            color = (if (remainingSeconds <= 8) ContinuityTokens.CrimsonDanger else ContinuityTokens.EmeraldLive)
                                .copy(alpha = 0.16f)
                        ) {
                            Text(
                                text = "${remainingSeconds}s",
                                modifier = Modifier
                                    .padding(horizontal = 10.dp, vertical = 4.dp)
                                    .testTag("remote_auth_countdown_text"),
                                style = MaterialTheme.typography.labelMedium.copy(
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.Bold
                                ),
                                color = if (remainingSeconds <= 8) ContinuityTokens.CrimsonDanger else ContinuityTokens.EmeraldLive
                            )
                        }
                    }

                    // 30-second countdown progress bar
                    LinearProgressIndicator(
                        progress = { progress },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .clip(RoundedCornerShape(4.dp))
                            .testTag("remote_auth_countdown_bar"),
                        color = if (remainingSeconds <= 8) ContinuityTokens.CrimsonDanger else ContinuityTokens.EmeraldLive,
                        trackColor = MaterialTheme.colorScheme.surfaceContainerHighest
                    )

                    // Hostname & User metadata
                    Surface(
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.surfaceContainerHigh,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(14.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Computer,
                                    contentDescription = stringResource(R.string.remote_auth_host_label),
                                    tint = ContinuityTokens.SkyHighlight,
                                    modifier = Modifier.size(16.dp)
                                )
                                Text(
                                    text = "${stringResource(R.string.remote_auth_host_label)}: ${challenge.hostName}",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp)
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Person,
                                    contentDescription = stringResource(R.string.remote_auth_user_label),
                                    tint = ContinuityTokens.EmeraldLive,
                                    modifier = Modifier.size(16.dp)
                                )
                                Text(
                                    text = "${stringResource(R.string.remote_auth_user_label)}: ${challenge.userName}",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurface,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }
                    }

                    // Exact Command / Key Summary
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = stringResource(R.string.remote_auth_command_label),
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(14.dp),
                            color = MaterialTheme.colorScheme.surfaceContainerLowest,
                            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                        ) {
                            Text(
                                text = challenge.commandSummary,
                                modifier = Modifier
                                    .padding(14.dp)
                                    .testTag("remote_auth_command_summary"),
                                style = MaterialTheme.typography.bodyMedium.copy(
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.Medium
                                ),
                                color = MaterialTheme.colorScheme.onSurface
                            )
                        }
                    }

                    if (!errorMessage.isNullOrBlank()) {
                        Text(
                            text = errorMessage,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                            modifier = Modifier.testTag("remote_auth_error_text")
                        )
                    }

                    Text(
                        text = stringResource(R.string.remote_auth_security_footnote),
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )

                    // Action Buttons (min 48dp touch targets)
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        OutlinedButton(
                            onClick = { onDeny(pending) },
                            modifier = Modifier
                                .weight(1f)
                                .heightIn(min = 52.dp)
                                .testTag("remote_auth_deny_button"),
                            shape = RoundedCornerShape(14.dp),
                            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                        ) {
                            Icon(
                                imageVector = Icons.Default.Close,
                                contentDescription = stringResource(R.string.remote_auth_deny),
                                modifier = Modifier.size(18.dp)
                            )
                            Spacer(modifier = Modifier.width(6.dp))
                            Text(stringResource(R.string.remote_auth_deny))
                        }

                        Button(
                            onClick = { onApprove(pending) },
                            enabled = !isAuthenticating && remainingMs > 0L,
                            modifier = Modifier
                                .weight(1.35f)
                                .heightIn(min = 52.dp)
                                .testTag("remote_auth_approve_button"),
                            shape = RoundedCornerShape(14.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = ContinuityTokens.EmeraldLive,
                                contentColor = Color(0xFF022C22)
                            )
                        ) {
                            Icon(
                                imageVector = Icons.Default.Fingerprint,
                                contentDescription = stringResource(R.string.remote_auth_approve),
                                modifier = Modifier.size(20.dp)
                            )
                            Spacer(modifier = Modifier.width(8.dp))
                            Text(
                                text = stringResource(R.string.remote_auth_approve),
                                fontWeight = FontWeight.SemiBold
                            )
                        }
                    }
                }
            }
        }
    }
}
