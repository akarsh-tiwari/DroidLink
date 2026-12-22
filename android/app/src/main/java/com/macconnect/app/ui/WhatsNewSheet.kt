package com.macconnect.app.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.FolderZip
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.PhonelinkRing
import androidx.compose.material.icons.filled.QrCodeScanner
import androidx.compose.material.icons.filled.Slideshow
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.VerifiedUser
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

private data class WhatsNewFeatureItem(
    val icon: ImageVector,
    val title: String,
    val description: String
)

private val whatsNewV2Features = listOf(
    WhatsNewFeatureItem(
        icon = Icons.Default.AutoAwesome,
        title = "Zero-ADB Screen Mirroring & Remote Control (v3.0.0)",
        description = "Hardware H.264 MediaProjection streaming over mTLS 1.3 (port 47925) with full Accessibility touch/keyboard control — no Developer Options required."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.VerifiedUser,
        title = "Encrypted Virtual Webcam & Routerless Wi-Fi Direct QR (v3.0.0)",
        description = "End-to-end mTLS 1.3 webcam streaming on port 47924, 10s transfer failover to direct Wi-Fi LAN, and scannable WPA2 QR hotspot credentials."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.AutoAwesome,
        title = "Wireless Trackpad & macOS Keyboard",
        description = "Sub-15ms cursor acceleration, tap/two-finger click, smooth scroll, pinch-to-zoom, drag-and-drop & macOS shortcut bar."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.Slideshow,
        title = "Reverse Audio Streaming: Mac → Phone (v2.5.0)",
        description = "Native ScreenCaptureKit system audio streamed in low-latency Opus/PCM to Android speakers, Bluetooth, or wired headsets."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.Videocam,
        title = "Native CoreAudio Virtual Mic — Zero BlackHole (v2.5.0)",
        description = "Self-contained DroidLinkAudio.driver HAL plugin with shared-memory ring buffer & Android AEC/noise suppression."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.VerifiedUser,
        title = "BLE Proximity Auto-Lock & Biometric Auto-Unlock (v2.5.0)",
        description = "Kalman-filtered RSSI auto-lock with configurable grace timer and opt-in biometric-gated Mac unlock."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.QrCodeScanner,
        title = "Mutual-TLS 1.3 & Fast CameraX QR Pairing",
        description = "Sub-second ML Kit CameraX QR scan with ECDSA P-256 certificate pinning and zero cloud trust."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.Sync,
        title = "Dual-Engine Auto-Reconnect",
        description = "Automatic USB ADB (47931/47932) + Wi-Fi 5GHz (47921/47922) failover with 2s→4s→8s recovery."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.NotificationsActive,
        title = "Notification & SMS/Call Sync",
        description = "Mirror live Android alerts, reply to notifications & SMS threads inline, and answer/decline calls on Mac."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.ContentPaste,
        title = "Universal Clipboard History",
        description = "Encrypted bidirectional clipboard sync with searchable multi-item history across Mac and Android."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.FolderZip,
        title = "High-Speed TCP File & Folder Sync",
        description = "Chunked SHA-256 verified AirDrop-style file/folder transfers plus Wi-Fi Auto Photo Backup."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.Slideshow,
        title = "Slide & Media Remote",
        description = "Control macOS Keynote/PowerPoint presentations, Now Playing tracks, and volume from your phone."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.Videocam,
        title = "Virtual Camera & Mic Bridge",
        description = "Stream Android hardware H.264 camera & low-latency PCM mic audio straight to macOS."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.PhonelinkRing,
        title = "Find My Phone",
        description = "Trigger max-volume alarm, lockscreen alert, and LED flashlight strobe even in silent/DND mode."
    ),
    WhatsNewFeatureItem(
        icon = Icons.Default.Language,
        title = "Web Companion",
        description = "Local browser hub (port 47980) for instant clipboard and file sharing from iPhone or any browser."
    )
)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WhatsNewSheet(onDismiss: () -> Unit) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surface
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(44.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.14f)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Default.AutoAwesome,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary
                    )
                }
                Column {
                    Text(
                        text = "What's New in DroidLink v3.0.0",
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold
                    )
                    Text(
                        text = "Zero-Cloud Continuity Ecosystem · Mutual-TLS 1.3",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 420.dp),
                contentPadding = PaddingValues(vertical = 4.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                items(whatsNewV2Features) { item ->
                    Surface(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        color = MaterialTheme.colorScheme.surfaceContainer,
                        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Row(
                            modifier = Modifier.padding(12.dp),
                            verticalAlignment = Alignment.Top,
                            horizontalArrangement = Arrangement.spacedBy(12.dp)
                        ) {
                            Box(
                                modifier = Modifier
                                    .size(34.dp)
                                    .clip(CircleShape)
                                    .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.12f)),
                                contentAlignment = Alignment.Center
                            ) {
                                Icon(
                                    imageVector = item.icon,
                                    contentDescription = null,
                                    tint = MaterialTheme.colorScheme.primary,
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Text(
                                    text = item.title,
                                    style = MaterialTheme.typography.titleSmall,
                                    fontWeight = FontWeight.SemiBold
                                )
                                Text(
                                    text = item.description,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                        }
                    }
                }
            }

            Text(
                text = "Built with DroidLink by Vaibhav Tripathi",
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.align(Alignment.CenterHorizontally)
            )

            Button(
                onClick = onDismiss,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(48.dp),
                shape = RoundedCornerShape(14.dp)
            ) {
                Text("Continue to DroidLink v3.0.0")
            }
        }
    }
}

@Composable
fun LicenseAndCreditsCard(modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(
                    imageVector = Icons.Default.VerifiedUser,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.primary,
                    modifier = Modifier.size(20.dp)
                )
                Text(
                    text = "License & Credits",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold
                )
            }
            Text(
                text = "DroidLink v3.0.0 — Created by Vaibhav Tripathi. Source-Available Dual License: Free for personal & non-commercial use with attribution; commercial use requires a royalty license.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurface
            )
            Text(
                text = "Required Attribution: \"Built with DroidLink by Vaibhav Tripathi\" (Personal/Non-Commercial) · \"Powered by DroidLink — Created by Vaibhav Tripathi\" (Commercial).",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}
