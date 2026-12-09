package com.droidlink.app.pairing

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Size
import androidx.annotation.OptIn
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ExperimentalGetImage
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import com.droidlink.app.protocol.CompactQRPayload
import com.droidlink.app.protocol.DroidLinkPorts
import com.droidlink.app.protocol.ProtocolCodec
import com.google.mlkit.vision.barcode.BarcodeScannerOptions
import com.google.mlkit.vision.barcode.BarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.common.InputImage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

@Serializable
data class NearbyMacBeacon(
    val v: Int = DroidLinkPorts.PROTOCOL_VERSION,
    val deviceId: String,
    val deviceName: String,
    val platform: String = "macos",
    val ips: List<String> = emptyList(),
    val wsPort: Int = DroidLinkPorts.WS_PORT,
    val certFingerprint: String = "",
    val pairingToken: String? = null,
    val pairingOpen: Boolean = false
)

data class DiscoveredMac(
    val deviceId: String,
    val deviceName: String,
    val ips: List<String>,
    val wsPort: Int,
    val certFingerprint: String,
    val pairingToken: String?,
    val pairingOpen: Boolean,
    val lastSeenMs: Long
)

/**
 * Discovers nearby Macs simultaneously via UDP discovery beacons (port 47923)
 * and Android NSD / mDNS (`_droidlink._tcp.`) for instant 1-tap pairing.
 */
class NearbyMacDiscoveryManager(context: Context) {
    private val appContext = context.applicationContext
    private val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _nearbyMacs = MutableStateFlow<List<DiscoveredMac>>(emptyList())
    val nearbyMacs: StateFlow<List<DiscoveredMac>> = _nearbyMacs.asStateFlow()

    private val discoveredMap = LinkedHashMap<String, DiscoveredMac>()
    private var udpJob: Job? = null
    private var pruneJob: Job? = null
    private var nsdListener: NsdManager.DiscoveryListener? = null
    private var udpSocket: DatagramSocket? = null

    fun start() {
        startUdpListener()
        startNsdDiscovery()
        startPruner()
    }

    fun stop() {
        udpJob?.cancel()
        udpJob = null
        pruneJob?.cancel()
        pruneJob = null
        runCatching { udpSocket?.close() }
        udpSocket = null
        nsdListener?.let { listener ->
            runCatching { nsdManager.stopServiceDiscovery(listener) }
        }
        nsdListener = null
    }

    private fun startUdpListener() {
        if (udpJob != null) return
        udpJob = scope.launch {
            runCatching {
                val socket = DatagramSocket(DroidLinkPorts.DISCOVERY_UDP_PORT).apply {
                    broadcast = true
                    reuseAddress = true
                }
                udpSocket = socket
                val buffer = ByteArray(4096)
                while (isActive) {
                    val packet = DatagramPacket(buffer, buffer.size)
                    socket.receive(packet)
                    val text = String(packet.data, 0, packet.length, Charsets.UTF_8)
                    runCatching {
                        val beacon = ProtocolCodec.json.decodeFromString(NearbyMacBeacon.serializer(), text)
                        if (beacon.platform == "macos") {
                            val senderIp = packet.address?.hostAddress
                            val mergedIps = buildList {
                                if (!senderIp.isNullOrBlank()) add(senderIp)
                                beacon.ips.forEach { ip -> if (ip !in this) add(ip) }
                            }
                            upsertDiscovered(
                                DiscoveredMac(
                                    deviceId = beacon.deviceId,
                                    deviceName = beacon.deviceName,
                                    ips = mergedIps,
                                    wsPort = beacon.wsPort,
                                    certFingerprint = beacon.certFingerprint,
                                    pairingToken = beacon.pairingToken,
                                    pairingOpen = beacon.pairingOpen,
                                    lastSeenMs = System.currentTimeMillis()
                                )
                            )
                        }
                    }
                }
            }
        }
    }

    private fun startNsdDiscovery() {
        if (nsdListener != null) return
        val listener = object : NsdManager.DiscoveryListener {
            override fun onStartDiscoveryFailed(serviceType: String?, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String?, errorCode: Int) {}
            override fun onDiscoveryStarted(serviceType: String?) {}
            override fun onDiscoveryStopped(serviceType: String?) {}
            override fun onServiceLost(serviceInfo: NsdServiceInfo?) {}

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (!serviceInfo.serviceType.contains("_droidlink._tcp")) return
                runCatching {
                    @Suppress("DEPRECATION")
                    nsdManager.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(info: NsdServiceInfo?, errorCode: Int) {}
                        override fun onServiceResolved(resolved: NsdServiceInfo) {
                            val host = resolved.host?.hostAddress ?: return
                            val attrs = resolved.attributes
                            val deviceId = attrs["id"]?.toString(Charsets.UTF_8) ?: resolved.serviceName
                            val fp = attrs["fp"]?.toString(Charsets.UTF_8).orEmpty()
                            upsertDiscovered(
                                DiscoveredMac(
                                    deviceId = deviceId,
                                    deviceName = resolved.serviceName,
                                    ips = listOf(host),
                                    wsPort = resolved.port.takeIf { it > 0 } ?: DroidLinkPorts.WS_PORT,
                                    certFingerprint = fp,
                                    pairingToken = null,
                                    pairingOpen = false,
                                    lastSeenMs = System.currentTimeMillis()
                                )
                            )
                        }
                    })
                }
            }
        }
        nsdListener = listener
        runCatching {
            nsdManager.discoverServices(
                DroidLinkPorts.MDNS_SERVICE_TYPE,
                NsdManager.PROTOCOL_DNS_SD,
                listener
            )
        }
    }

    private fun startPruner() {
        pruneJob?.cancel()
        pruneJob = scope.launch {
            while (isActive) {
                delay(3_000)
                val cutoff = System.currentTimeMillis() - 8_000
                synchronized(discoveredMap) {
                    val stale = discoveredMap.values.filter { it.lastSeenMs < cutoff }.map { it.deviceId }
                    if (stale.isNotEmpty()) {
                        stale.forEach { discoveredMap.remove(it) }
                        _nearbyMacs.value = discoveredMap.values.toList()
                    }
                }
            }
        }
    }

    private fun upsertDiscovered(mac: DiscoveredMac) {
        synchronized(discoveredMap) {
            val prev = discoveredMap[mac.deviceId]
            val merged = if (prev != null) {
                mac.copy(
                    ips = (mac.ips + prev.ips).distinct(),
                    certFingerprint = mac.certFingerprint.ifBlank { prev.certFingerprint },
                    pairingToken = mac.pairingToken ?: prev.pairingToken,
                    pairingOpen = mac.pairingOpen || prev.pairingOpen
                )
            } else {
                mac
            }
            discoveredMap[mac.deviceId] = merged
            _nearbyMacs.value = discoveredMap.values.toList()
        }
    }
}

/**
 * Sub-300ms CameraX + ML Kit QR-only analyzer.
 * Restricts decoding strictly to `Barcode.FORMAT_QR_CODE` at 1280x720 with STRATEGY_KEEP_ONLY_LATEST.
 */
class FastQRCodeAnalyzer(
    private val onQrLocked: (CompactQRPayload) -> Unit
) : ImageAnalysis.Analyzer {

    private val locked = AtomicBoolean(false)

    private val scanner = BarcodeScanning.getClient(
        BarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
            .build()
    )

    fun resetLock() {
        locked.set(false)
    }

    @OptIn(ExperimentalGetImage::class)
    override fun analyze(imageProxy: ImageProxy) {
        if (locked.get()) {
            imageProxy.close()
            return
        }
        val mediaImage = imageProxy.image
        if (mediaImage == null) {
            imageProxy.close()
            return
        }

        val input = InputImage.fromMediaImage(mediaImage, imageProxy.imageInfo.rotationDegrees)
        scanner.process(input)
            .addOnSuccessListener { barcodes ->
                for (barcode in barcodes) {
                    val raw = barcode.rawValue ?: continue
                    if (raw.startsWith("dl2://")) {
                        val parsed = runCatching { CompactQRPayload.decodeURI(raw) }.getOrNull()
                        if (parsed != null && locked.compareAndSet(false, true)) {
                            onQrLocked(parsed)
                            break
                        }
                    }
                }
            }
            .addOnCompleteListener {
                imageProxy.close()
            }
    }

    fun close() {
        scanner.close()
    }
}

/**
 * Jetpack Compose sub-second QR Scanner + Nearby 1-Tap Pairing UI.
 * Features:
 * - QR_CODE-only ML Kit pipeline (<300ms lock)
 * - Periodic center auto-focus metering
 * - Torch toggle
 * - Haptic lock feedback
 * - Nearby 1-tap Mac cards via mDNS + UDP beacons
 */
@Composable
fun FastQRScannerScreen(
    discoveryManager: NearbyMacDiscoveryManager,
    onQrPayloadScanned: (CompactQRPayload) -> Unit,
    onNearbyMacSelected: (DiscoveredMac) -> Unit,
    onCancel: () -> Unit
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val nearbyMacs by discoveryManager.nearbyMacs.collectAsState()

    var torchEnabled by remember { mutableStateOf(false) }
    var boundCamera by remember { mutableStateOf<Camera?>(null) }
    var statusLabel by remember { mutableStateOf("Align Mac QR code inside frame") }

    val analyzerExecutor = remember { Executors.newSingleThreadExecutor() }
    val analyzer = remember {
        FastQRCodeAnalyzer { payload ->
            triggerLockHaptic(context)
            statusLabel = "Locked onto ${payload.n}!"
            onQrPayloadScanned(payload)
        }
    }

    DisposableEffect(Unit) {
        discoveryManager.start()
        onDispose {
            discoveryManager.stop()
            analyzer.close()
            analyzerExecutor.shutdown()
        }
    }

    // Center auto-focus pulse every 2.5s for instant crisp QR lock
    LaunchedEffect(boundCamera) {
        while (boundCamera != null) {
            boundCamera?.let { cam ->
                val factory = androidx.camera.core.SurfaceOrientedMeteringPointFactory(1f, 1f)
                val centerPoint = factory.createPoint(0.5f, 0.5f)
                val action = FocusMeteringAction.Builder(centerPoint, FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE)
                    .setAutoCancelDuration(2, TimeUnit.SECONDS)
                    .build()
                runCatching { cam.cameraControl.startFocusAndMetering(action) }
            }
            delay(2_500)
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.surface)
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .weight(1.3f)
        ) {
            AndroidView(
                modifier = Modifier.fillMaxSize(),
                factory = { ctx ->
                    val previewView = PreviewView(ctx).apply {
                        implementationMode = PreviewView.ImplementationMode.PERFORMANCE
                        scaleType = PreviewView.ScaleType.FILL_CENTER
                    }
                    val cameraProviderFuture = ProcessCameraProvider.getInstance(ctx)
                    cameraProviderFuture.addListener({
                        val cameraProvider = cameraProviderFuture.get()
                        val preview = Preview.Builder().build().also {
                            it.setSurfaceProvider(previewView.surfaceProvider)
                        }

                        val resolutionSelector = ResolutionSelector.Builder()
                            .setResolutionStrategy(
                                ResolutionStrategy(
                                    Size(1280, 720),
                                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER
                                )
                            )
                            .build()

                        val imageAnalysis = ImageAnalysis.Builder()
                            .setResolutionSelector(resolutionSelector)
                            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                            .build()
                            .also { analysis ->
                                analysis.setAnalyzer(analyzerExecutor, analyzer)
                            }

                        runCatching {
                            cameraProvider.unbindAll()
                            boundCamera = cameraProvider.bindToLifecycle(
                                lifecycleOwner,
                                CameraSelector.DEFAULT_BACK_CAMERA,
                                preview,
                                imageAnalysis
                            )
                        }
                    }, ContextCompat.getMainExecutor(ctx))
                    previewView
                }
            )

            // Center viewfinder reticle
            Box(
                modifier = Modifier
                    .size(240.dp)
                    .align(Alignment.Center)
                    .clip(RoundedCornerShape(20.dp))
                    .border(BorderStroke(3.dp, Color(0xFF4ADE80)), RoundedCornerShape(20.dp))
            )

            // Top overlay controls (Torch & Cancel)
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(16.dp)
                    .align(Alignment.TopCenter),
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                FilledTonalButton(onClick = onCancel) {
                    Text("Close")
                }
                FilledTonalButton(
                    onClick = {
                        torchEnabled = !torchEnabled
                        boundCamera?.cameraControl?.enableTorch(torchEnabled)
                    }
                ) {
                    Text(if (torchEnabled) "Torch Off" else "Torch On")
                }
            }

            Surface(
                color = Color.Black.copy(alpha = 0.65f),
                shape = RoundedCornerShape(24.dp),
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(bottom = 16.dp)
            ) {
                Text(
                    text = statusLabel,
                    color = Color.White,
                    style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
                )
            }
        }

        // Nearby 1-Tap Pairing Drawer
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .weight(0.7f)
                .padding(16.dp)
        ) {
            Text(
                text = "Nearby Macs (1-Tap Pair)",
                style = MaterialTheme.typography.titleMedium
            )
            Spacer(modifier = Modifier.height(8.dp))

            if (nearbyMacs.isEmpty()) {
                Text(
                    text = "Searching local Wi-Fi via mDNS & UDP…",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            } else {
                LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(nearbyMacs, key = { it.deviceId }) { mac ->
                        Card(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    triggerLockHaptic(context)
                                    onNearbyMacSelected(mac)
                                },
                            colors = CardDefaults.cardColors(
                                containerColor = MaterialTheme.colorScheme.secondaryContainer
                            )
                        ) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(12.dp),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column {
                                    Text(mac.deviceName, style = MaterialTheme.typography.titleSmall)
                                    Text(
                                        text = "${mac.ips.firstOrNull() ?: "mDNS"}:${mac.wsPort}" +
                                            if (mac.pairingOpen) " • Ready" else "",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                                Button(onClick = {
                                    triggerLockHaptic(context)
                                    onNearbyMacSelected(mac)
                                }) {
                                    Text("Pair")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun triggerLockHaptic(context: Context) {
    runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
            vm.defaultVibrator.vibrate(VibrationEffect.createPredefined(VibrationEffect.EFFECT_HEAVY_CLICK))
        } else {
            @Suppress("DEPRECATION")
            val vibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            vibrator.vibrate(VibrationEffect.createOneShot(40, VibrationEffect.DEFAULT_AMPLITUDE))
        }
    }
}
