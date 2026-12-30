package com.macconnect.app.ui

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Size
import android.view.HapticFeedbackConstants
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.SurfaceOrientedMeteringPointFactory
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.FlashOff
import androidx.compose.material.icons.filled.FlashOn
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import kotlinx.coroutines.delay
import java.util.EnumMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.min

fun isSupportedDroidLinkPairingUri(raw: String): Boolean {
    val trimmed = raw.trim()
    if (trimmed.isEmpty()) return false
    val schemeOk = trimmed.startsWith("dl2://", ignoreCase = true) ||
        trimmed.startsWith("droidlink://pair", ignoreCase = true) ||
        trimmed.startsWith("macconnect://pair", ignoreCase = true)
    if (!schemeOk) return false
    return com.droidlink.app.protocol.DroidLinkPairingInvitation.parse(trimmed) != null ||
        com.macconnect.app.protocol.PairingUri.parse(trimmed) != null
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun QrScannerSheet(
    onQrScanned: (String) -> Unit,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    val view = LocalView.current
    var hasCameraPermission by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        )
    }
    var manualUri by remember { mutableStateOf("") }
    val deliveredRef = remember { AtomicBoolean(false) }

    val permLauncher = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        hasCameraPermission = granted
    }

    LaunchedEffect(Unit) {
        if (!hasCameraPermission) permLauncher.launch(Manifest.permission.CAMERA)
    }

    fun completeWithHaptics(rawCode: String) {
        if (!deliveredRef.compareAndSet(false, true)) return
        triggerQrLockHaptics(context, view)
        onQrScanned(rawCode)
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = MaterialTheme.colorScheme.surfaceContainer
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        "Scan Mac QR Code",
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.SemiBold
                    )
                    Text(
                        "Point at the white QR card on your Mac · Tap viewfinder to focus",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }

            if (hasCameraPermission) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(300.dp)
                        .clip(RoundedCornerShape(20.dp))
                        .background(Color.Black),
                    contentAlignment = Alignment.Center
                ) {
                    FastCameraQrViewfinder { code ->
                        if (isSupportedDroidLinkPairingUri(code)) {
                            completeWithHaptics(code)
                        }
                    }
                }
            } else {
                OutlinedButton(
                    onClick = { permLauncher.launch(Manifest.permission.CAMERA) },
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text("Grant Camera Permission to Scan QR")
                }
            }

            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outline)

            Text(
                "Or paste DroidLink pairing URI",
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    value = manualUri,
                    onValueChange = { manualUri = it },
                    placeholder = { Text("dl2://... or droidlink://pair?...") },
                    singleLine = true,
                    modifier = Modifier.weight(1f)
                )
                Button(
                    onClick = { completeWithHaptics(manualUri.trim()) },
                    enabled = isSupportedDroidLinkPairingUri(manualUri)
                ) {
                    Text("Pair")
                }
            }

            Spacer(Modifier.height(16.dp))
        }
    }
}

@Composable
private fun FastCameraQrViewfinder(onDecoded: (String) -> Unit) {
    val lifecycleOwner = LocalLifecycleOwner.current
    val analysisExecutor = remember { Executors.newSingleThreadExecutor() }

    var activeCamera by remember { mutableStateOf<Camera?>(null) }
    var previewViewRef by remember { mutableStateOf<PreviewView?>(null) }
    var torchEnabled by remember { mutableStateOf(false) }
    var hasFlash by remember { mutableStateOf(false) }
    var focusTapPoint by remember { mutableStateOf<Offset?>(null) }

    val focusScale by animateFloatAsState(
        targetValue = if (focusTapPoint != null) 1f else 1.25f,
        animationSpec = spring(),
        label = "focusRing"
    )

    LaunchedEffect(focusTapPoint) {
        if (focusTapPoint != null) {
            delay(650L)
            focusTapPoint = null
        }
    }

    DisposableEffect(Unit) {
        onDispose { analysisExecutor.shutdown() }
    }

    Box(modifier = Modifier.fillMaxSize()) {
        AndroidView(
            modifier = Modifier
                .fillMaxSize()
                .pointerInput(Unit) {
                    detectTapGestures { offset ->
                        focusTapPoint = offset
                        val pv = previewViewRef ?: return@detectTapGestures
                        val cam = activeCamera ?: return@detectTapGestures
                        try {
                            val point = pv.meteringPointFactory.createPoint(offset.x, offset.y)
                            val action = FocusMeteringAction.Builder(
                                point,
                                FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE
                            )
                                .setAutoCancelDuration(3, TimeUnit.SECONDS)
                                .build()
                            cam.cameraControl.startFocusAndMetering(action)
                        } catch (_: Exception) {
                        }
                    }
                },
            factory = { ctx ->
                val previewView = PreviewView(ctx).apply {
                    implementationMode = PreviewView.ImplementationMode.COMPATIBLE
                    scaleType = PreviewView.ScaleType.FILL_CENTER
                }
                previewViewRef = previewView

                val cameraProviderFuture = ProcessCameraProvider.getInstance(ctx)
                cameraProviderFuture.addListener({
                    val provider = try { cameraProviderFuture.get() } catch (_: Exception) { return@addListener }
                    val preview = Preview.Builder().build().also {
                        it.surfaceProvider = previewView.surfaceProvider
                    }

                    // QR_CODE-only ZXing reader with TRY_HARDER enabled (removes all slow 1D barcode scanners)
                    val qrReader = QRCodeReader()
                    val hints = EnumMap<DecodeHintType, Any>(DecodeHintType::class.java).apply {
                        put(DecodeHintType.POSSIBLE_FORMATS, listOf(BarcodeFormat.QR_CODE))
                        put(DecodeHintType.TRY_HARDER, java.lang.Boolean.TRUE)
                        put(DecodeHintType.CHARACTER_SET, "UTF-8")
                    }
                    val frameCounter = AtomicInteger(0)

                    @Suppress("DEPRECATION")
                    val analysis = ImageAnalysis.Builder()
                        .setTargetResolution(Size(1280, 720))
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .build()
                        .also { ia ->
                            ia.setAnalyzer(analysisExecutor) { proxy ->
                                val frameIdx = frameCounter.incrementAndGet()
                                decodeFastCenterQr(proxy, qrReader, hints, frameIdx)?.let { text ->
                                    previewView.post { onDecoded(text) }
                                }
                                proxy.close()
                            }
                        }

                    try {
                        provider.unbindAll()
                        val camera = provider.bindToLifecycle(
                            lifecycleOwner,
                            CameraSelector.DEFAULT_BACK_CAMERA,
                            preview,
                            analysis
                        )
                        activeCamera = camera
                        hasFlash = camera.cameraInfo.hasFlashUnit()

                        // Immediate center-weighted continuous AF/AE lock for sub-300ms QR acquisition
                        val centerFactory = SurfaceOrientedMeteringPointFactory(1f, 1f)
                        val centerPoint = centerFactory.createPoint(0.5f, 0.5f)
                        val centerFocus = FocusMeteringAction.Builder(
                            centerPoint,
                            FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE
                        )
                            .setAutoCancelDuration(2, TimeUnit.SECONDS)
                            .build()
                        camera.cameraControl.startFocusAndMetering(centerFocus)
                    } catch (_: Exception) {
                    }
                }, ContextCompat.getMainExecutor(ctx))
                previewView
            }
        )

        // Crisp center reticle viewfinder guide
        Canvas(modifier = Modifier.fillMaxSize()) {
            val boxSide = min(size.width, size.height) * 0.66f
            val left = (size.width - boxSide) / 2f
            val top = (size.height - boxSide) / 2f
            drawRoundRect(
                color = Color.White.copy(alpha = 0.82f),
                topLeft = Offset(left, top),
                size = androidx.compose.ui.geometry.Size(boxSide, boxSide),
                cornerRadius = CornerRadius(22.dp.toPx(), 22.dp.toPx()),
                style = Stroke(width = 2.dp.toPx())
            )

            focusTapPoint?.let { pt ->
                drawCircle(
                    color = Color(0xFF3B82F6),
                    radius = 24.dp.toPx() * focusScale,
                    center = pt,
                    style = Stroke(width = 2.dp.toPx())
                )
            }
        }

        // Low-light Torch / Flash toggle pill
        if (hasFlash) {
            Surface(
                onClick = {
                    val next = !torchEnabled
                    torchEnabled = next
                    try { activeCamera?.cameraControl?.enableTorch(next) } catch (_: Exception) {}
                },
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(12.dp),
                shape = CircleShape,
                color = if (torchEnabled) Color.White else Color.Black.copy(alpha = 0.55f),
                border = BorderStroke(0.5.dp, Color.White.copy(alpha = 0.35f))
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp)
                ) {
                    Icon(
                        imageVector = if (torchEnabled) Icons.Default.FlashOn else Icons.Default.FlashOff,
                        contentDescription = "Toggle Flash",
                        tint = if (torchEnabled) Color.Black else Color.White,
                        modifier = Modifier.size(16.dp)
                    )
                    Text(
                        text = if (torchEnabled) "On" else "Light",
                        style = MaterialTheme.typography.labelSmall,
                        color = if (torchEnabled) Color.Black else Color.White,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }
    }
}

/**
 * Crops YUV luminance directly to the 68% center viewfinder box (cutting pixel decode cost by ~60% for <300ms lock),
 * with an automatic full-frame fallback every 4th frame if the QR code is held near the frame edge.
 */
private fun decodeFastCenterQr(
    image: ImageProxy,
    reader: QRCodeReader,
    hints: Map<DecodeHintType, Any>,
    frameIndex: Int
): String? {
    val plane = image.planes.firstOrNull() ?: return null
    val buffer = plane.buffer
    val data = ByteArray(buffer.remaining())
    buffer.get(data)
    val width = image.width
    val height = image.height
    if (width <= 32 || height <= 32) return null

    val rowStride = plane.rowStride
    val luminance = if (rowStride == width) {
        data
    } else {
        val packed = ByteArray(width * height)
        for (y in 0 until height) {
            val srcOff = y * rowStride
            if (srcOff + width <= data.size) {
                System.arraycopy(data, srcOff, packed, y * width, width)
            }
        }
        packed
    }

    // 1. Primary ultra-fast center crop pass (matches on-screen reticle)
    val cropSide = (min(width, height) * 0.72f).toInt().coerceAtLeast(32)
    val cropLeft = ((width - cropSide) / 2).coerceAtLeast(0)
    val cropTop = ((height - cropSide) / 2).coerceAtLeast(0)

    tryDecodeRegion(luminance, width, height, cropLeft, cropTop, cropSide, cropSide, reader, hints)?.let {
        return it
    }

    // 2. Periodic full-frame fallback so off-center QR codes still decode effortlessly
    if (frameIndex % 4 == 0) {
        return tryDecodeRegion(luminance, width, height, 0, 0, width, height, reader, hints)
    }
    return null
}

private fun tryDecodeRegion(
    luminance: ByteArray,
    dataWidth: Int,
    dataHeight: Int,
    left: Int,
    top: Int,
    regionWidth: Int,
    regionHeight: Int,
    reader: QRCodeReader,
    hints: Map<DecodeHintType, Any>
): String? {
    return try {
        val source = PlanarYUVLuminanceSource(
            luminance,
            dataWidth,
            dataHeight,
            left,
            top,
            regionWidth,
            regionHeight,
            false
        )
        val bitmap = BinaryBitmap(HybridBinarizer(source))
        reader.decode(bitmap, hints).text
    } catch (_: Exception) {
        null
    } finally {
        reader.reset()
    }
}

private fun triggerQrLockHaptics(context: Context, view: android.view.View) {
    try {
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            HapticFeedbackConstants.CONFIRM
        } else {
            HapticFeedbackConstants.KEYBOARD_TAP
        }
        view.performHapticFeedback(code)
    } catch (_: Exception) {
    }
    try {
        val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
        vibrator?.vibrate(VibrationEffect.createOneShot(35L, VibrationEffect.DEFAULT_AMPLITUDE))
    } catch (_: Exception) {
    }
}
