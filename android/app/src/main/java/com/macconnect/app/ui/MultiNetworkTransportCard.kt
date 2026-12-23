package com.macconnect.app.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Hub
import androidx.compose.material.icons.filled.Public
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Router
import androidx.compose.material.icons.filled.Usb
import androidx.compose.material.icons.filled.VpnKey
import androidx.compose.material.icons.filled.Wifi
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.droidlink.app.network.MultiNetworkUiState
import com.droidlink.app.network.ZeroDevTransportMode
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import com.macconnect.app.R

@Composable
fun MultiNetworkTransportCard(
    context: Context,
    state: MultiNetworkUiState,
    onRefresh: () -> Unit,
    onStartLocalHotspot: () -> Unit,
    onStopLocalHotspot: () -> Unit,
    onProbeStun: () -> Unit,
    modifier: Modifier = Modifier
) {
    var copiedHotspotPass by remember { mutableStateOf(false) }

    val hotspotQrBitmap: Bitmap? = remember(state.localHotspot.qrPayload) {
        val payload = state.localHotspot.qrPayload ?: return@remember null
        runCatching { createQrBitmap(payload, sizePx = 380) }.getOrNull()
    }

    Surface(
        modifier = modifier
            .fillMaxWidth()
            .testTag("multi_network_transport_card"),
        shape = RoundedCornerShape(18.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        border = BorderStroke(0.5.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Box(
                    modifier = Modifier
                        .size(40.dp)
                        .clip(CircleShape)
                        .background(MaterialTheme.colorScheme.tertiary.copy(alpha = 0.14f)),
                    contentAlignment = Alignment.Center
                ) {
                    Icon(
                        imageVector = Icons.Default.Hub,
                        contentDescription = stringResource(R.string.multi_network_card_title),
                        tint = MaterialTheme.colorScheme.tertiary
                    )
                }
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = stringResource(R.string.multi_network_card_title),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        text = state.statusDetail,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                IconButton(
                    onClick = onRefresh,
                    modifier = Modifier.testTag("refresh_multi_network_button")
                ) {
                    Icon(
                        imageVector = Icons.Default.Refresh,
                        contentDescription = "Refresh 4-mode network transports"
                    )
                }
            }

            // 4-Mode Zero-Developer-Options Status Matrix
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                TransportModeRow(
                    icon = Icons.Default.Usb,
                    title = "Mode 2 · Zero-ADB USB Tethering",
                    detail = state.usbTetheringIp?.let { "$it (${state.usbTetheringInterface ?: "usb"})" }
                        ?: "Plug USB cable + enable USB Tethering (no ADB)",
                    active = state.usbTetheringIp != null,
                    isPreferred = state.activeMode == ZeroDevTransportMode.USB_TETHERING
                )
                TransportModeRow(
                    icon = Icons.Default.Wifi,
                    title = "Mode 1 · Direct Wi-Fi / Local Hotspot",
                    detail = state.wifiLanIp ?: if (state.localHotspot.active) "Local Hotspot Active" else "No Wi-Fi LAN IP detected",
                    active = state.wifiLanIp != null || state.localHotspot.active,
                    isPreferred = state.activeMode == ZeroDevTransportMode.WIFI_LAN_OR_HOTSPOT
                )
                TransportModeRow(
                    icon = Icons.Default.VpnKey,
                    title = "Mode 3 · Mesh VPN (Tailscale / WireGuard)",
                    detail = state.meshVpnIp?.let { "${state.meshVpnType ?: "VPN"} · $it" }
                        ?: "Auto-detects Tailscale 100.64/10 & WireGuard",
                    active = state.meshVpnIp != null,
                    isPreferred = state.activeMode == ZeroDevTransportMode.MESH_VPN
                )
                TransportModeRow(
                    icon = Icons.Default.Public,
                    title = "Mode 4 · P2P STUN / ICE Hole-Punch",
                    detail = state.stunReflexive?.let { "${it.ip}:${it.port} (NAT reflexive)" }
                        ?: "Tap Probe STUN to traverse isolated Wi-Fi/NAT",
                    active = state.p2pHolePunchReady,
                    isPreferred = state.activeMode == ZeroDevTransportMode.P2P_WEBRTC_ICE
                )
            }

            if (state.localHotspot.active) {
                Surface(
                    shape = RoundedCornerShape(14.dp),
                    color = MaterialTheme.colorScheme.secondaryContainer.copy(alpha = 0.55f)
                ) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            if (hotspotQrBitmap != null) {
                                Surface(shape = RoundedCornerShape(10.dp), color = Color.White) {
                                    Image(
                                        bitmap = hotspotQrBitmap.asImageBitmap(),
                                        contentDescription = "LocalOnlyHotspot WPA2 QR Code",
                                        modifier = Modifier
                                            .size(116.dp)
                                            .padding(6.dp)
                                            .testTag("local_hotspot_qr_image")
                                    )
                                }
                            }
                            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Text("LocalOnlyHotspot SSID", style = MaterialTheme.typography.labelSmall)
                                Text(
                                    text = state.localHotspot.ssid.orEmpty(),
                                    style = MaterialTheme.typography.bodyMedium,
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.SemiBold
                                )
                                Text("WPA2 Passphrase", style = MaterialTheme.typography.labelSmall)
                                Text(
                                    text = state.localHotspot.passphrase.orEmpty(),
                                    style = MaterialTheme.typography.bodyMedium,
                                    fontFamily = FontFamily.Monospace,
                                    fontWeight = FontWeight.SemiBold
                                )
                            }
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            FilledTonalButton(
                                onClick = {
                                    val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                    cm?.setPrimaryClip(
                                        ClipData.newPlainText(
                                            "DroidLink Hotspot Password",
                                            state.localHotspot.passphrase.orEmpty()
                                        )
                                    )
                                    copiedHotspotPass = true
                                },
                                modifier = Modifier
                                    .weight(1f)
                                    .heightIn(min = 48.dp)
                                    .testTag("copy_local_hotspot_pass_button")
                            ) {
                                Icon(Icons.Default.ContentCopy, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(6.dp))
                                Text(if (copiedHotspotPass) "Copied" else "Copy Password")
                            }
                            OutlinedButton(
                                onClick = {
                                    copiedHotspotPass = false
                                    onStopLocalHotspot()
                                },
                                modifier = Modifier
                                    .heightIn(min = 48.dp)
                                    .testTag("stop_local_hotspot_button")
                            ) {
                                Text("Stop")
                            }
                        }
                    }
                }
            }

            if (!state.localHotspot.statusMessage.isNullOrBlank() && !state.localHotspot.active) {
                Text(
                    text = state.localHotspot.statusMessage,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Button(
                    onClick = if (state.localHotspot.active) onStopLocalHotspot else onStartLocalHotspot,
                    modifier = Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .testTag("toggle_local_hotspot_button")
                ) {
                    Icon(Icons.Default.Router, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(if (state.localHotspot.active) "Stop Hotspot" else "Local Hotspot")
                }

                FilledTonalButton(
                    onClick = onProbeStun,
                    modifier = Modifier
                        .weight(1f)
                        .heightIn(min = 48.dp)
                        .testTag("probe_stun_p2p_button")
                ) {
                    Icon(Icons.Default.Public, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Probe STUN/ICE")
                }
            }
        }
    }
}

@Composable
private fun TransportModeRow(
    icon: ImageVector,
    title: String,
    detail: String,
    active: Boolean,
    isPreferred: Boolean
) {
    Surface(
        shape = RoundedCornerShape(12.dp),
        color = if (active) {
            MaterialTheme.colorScheme.primaryContainer.copy(alpha = if (isPreferred) 0.55f else 0.30f)
        } else {
            MaterialTheme.colorScheme.surfaceContainerHigh.copy(alpha = 0.6f)
        }
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Icon(
                imageVector = icon,
                contentDescription = title,
                tint = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp)
            )
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold
                )
                Text(
                    text = detail,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
            if (active) {
                Surface(
                    shape = RoundedCornerShape(999.dp),
                    color = MaterialTheme.colorScheme.primary.copy(alpha = 0.16f)
                ) {
                    Text(
                        text = if (isPreferred) "ACTIVE" else "READY",
                        style = MaterialTheme.typography.labelSmall,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 3.dp)
                    )
                }
            }
        }
    }
}

private fun createQrBitmap(content: String, sizePx: Int): Bitmap {
    val bitMatrix = QRCodeWriter().encode(content, BarcodeFormat.QR_CODE, sizePx, sizePx)
    val width = bitMatrix.width
    val height = bitMatrix.height
    val pixels = IntArray(width * height)
    for (y in 0 until height) {
        val offset = y * width
        for (x in 0 until width) {
            pixels[offset + x] = if (bitMatrix[x, y]) android.graphics.Color.BLACK else android.graphics.Color.WHITE
        }
    }
    return Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).apply {
        setPixels(pixels, 0, width, 0, 0, width, height)
    }
}
