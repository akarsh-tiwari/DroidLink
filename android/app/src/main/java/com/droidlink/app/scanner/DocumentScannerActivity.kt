// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.scanner

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.DocumentScanner
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

private val ScannerObsidianColorScheme = darkColorScheme(
    primary = Color(0xFF38BDF8),
    secondary = Color(0xFF10B981),
    background = Color(0xFF0B0F17),
    surface = Color(0xFF131A26),
    surfaceVariant = Color(0xFF1E293B),
    onBackground = Color(0xFFF8FAFC),
    onSurface = Color(0xFFF8FAFC)
)

/**
 * `[FEAT-7]` Continuity Document Scanner Activity powered by CameraX + on-device edge detection,
 * perspective crop, contrast enhancement, and multi-page PDF/PNG export back to Mac over mTLS.
 */
class DocumentScannerActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val scanId = intent.getStringExtra(EXTRA_SCAN_ID) ?: UUID.randomUUID().toString()
        val targetDeviceId = intent.getStringExtra(EXTRA_TARGET_DEVICE_ID).orEmpty()
        val outputFormat = intent.getStringExtra(EXTRA_OUTPUT_FORMAT) ?: "pdf"
        val maxPages = intent.getIntExtra(EXTRA_MAX_PAGES, 20).coerceIn(1, 50)
        val scannerModule = MacConnectApplication.repository(this).v2Bridge.documentScanner

        setContent {
            MaterialTheme(colorScheme = ScannerObsidianColorScheme) {
                DocumentScannerScreen(
                    scanId = scanId,
                    outputFormat = outputFormat,
                    maxPages = maxPages,
                    scansDirectory = scannerModule.scansDirectory,
                    onExportCompleted = { artifact ->
                        scannerModule.completeScanAndStreamToMac(
                            scanId = scanId,
                            targetDeviceId = targetDeviceId,
                            artifact = artifact
                        )
                        finish()
                    },
                    onClose = { finish() }
                )
            }
        }
    }

    companion object {
        const val EXTRA_SCAN_ID = "extra_scan_id"
        const val EXTRA_TARGET_DEVICE_ID = "extra_target_device_id"
        const val EXTRA_OUTPUT_FORMAT = "extra_output_format"
        const val EXTRA_MAX_PAGES = "extra_max_pages"
    }
}

@Composable
private fun DocumentScannerScreen(
    scanId: String,
    outputFormat: String,
    maxPages: Int,
    scansDirectory: File,
    onExportCompleted: (ScannedDocumentArtifact) -> Unit,
    onClose: () -> Unit
) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val scope = rememberCoroutineScope()

    var hasCameraPermission by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        )
    }
    val permissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        hasCameraPermission = granted
    }

    LaunchedEffect(Unit) {
        if (!hasCameraPermission) {
            permissionLauncher.launch(Manifest.permission.CAMERA)
        }
    }

    var selectedFilter by remember { mutableStateOf(ScanFilterMode.ENHANCED_COLOR) }
    var detectedQuad by remember { mutableStateOf(DocumentQuad.defaultDocumentFrame()) }
    var isCapturing by remember { mutableStateOf(false) }
    var isExporting by remember { mutableStateOf(false) }
    var statusBanner by remember { mutableStateOf<String?>(null) }
    val scannedPages = remember { mutableStateListOf<Bitmap>() }
    val imageCaptureRef = remember { mutableStateOf<ImageCapture?>(null) }

    DisposableEffect(Unit) {
        onDispose {
            scannedPages.forEach { bmp ->
                if (!bmp.isRecycled) bmp.recycle()
            }
            scannedPages.clear()
        }
    }

    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding()
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            // Top Bar
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Icon(
                        imageVector = Icons.Default.DocumentScanner,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary
                    )
                    Column {
                        Text(
                            text = stringResource(R.string.doc_scanner_title),
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = "${scannedPages.size}/$maxPages pages · ${outputFormat.uppercase()} over mTLS",
                            style = MaterialTheme.typography.bodySmall,
                            color = Color(0xFF94A3B8)
                        )
                    }
                }
                IconButton(
                    onClick = onClose,
                    modifier = Modifier.testTag("scanner_close_button")
                ) {
                    Icon(
                        imageVector = Icons.Default.Close,
                        contentDescription = stringResource(R.string.doc_scanner_close)
                    )
                }
            }

            // Camera Preview + Quad Overlay
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .clip(RoundedCornerShape(18.dp))
                    .background(MaterialTheme.colorScheme.surface)
                    .border(1.dp, MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(18.dp))
            ) {
                if (hasCameraPermission) {
                    AndroidView(
                        modifier = Modifier.fillMaxSize(),
                        factory = { ctx ->
                            val previewView = PreviewView(ctx).apply {
                                scaleType = PreviewView.ScaleType.FILL_CENTER
                            }
                            val cameraProviderFuture = ProcessCameraProvider.getInstance(ctx)
                            cameraProviderFuture.addListener({
                                val provider = cameraProviderFuture.get()
                                val preview = Preview.Builder().build().also {
                                    it.surfaceProvider = previewView.surfaceProvider
                                }
                                val capture = ImageCapture.Builder()
                                    .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
                                    .build()
                                imageCaptureRef.value = capture
                                runCatching {
                                    provider.unbindAll()
                                    provider.bindToLifecycle(
                                        lifecycleOwner,
                                        CameraSelector.DEFAULT_BACK_CAMERA,
                                        preview,
                                        capture
                                    )
                                }
                            }, ContextCompat.getMainExecutor(ctx))
                            previewView
                        }
                    )

                    // Live document corner quad overlay
                    Canvas(modifier = Modifier.fillMaxSize()) {
                        val tl = Offset(detectedQuad.topLeft.x * size.width, detectedQuad.topLeft.y * size.height)
                        val tr = Offset(detectedQuad.topRight.x * size.width, detectedQuad.topRight.y * size.height)
                        val br = Offset(detectedQuad.bottomRight.x * size.width, detectedQuad.bottomRight.y * size.height)
                        val bl = Offset(detectedQuad.bottomLeft.x * size.width, detectedQuad.bottomLeft.y * size.height)

                        val path = Path().apply {
                            moveTo(tl.x, tl.y)
                            lineTo(tr.x, tr.y)
                            lineTo(br.x, br.y)
                            lineTo(bl.x, bl.y)
                            close()
                        }
                        drawPath(path, color = Color(0x2838BDF8))
                        drawPath(path, color = Color(0xFF38BDF8), style = Stroke(width = 3.dp.toPx()))
                        for (pt in listOf(tl, tr, br, bl)) {
                            drawCircle(color = Color(0xFF10B981), radius = 7.dp.toPx(), center = pt)
                        }
                    }
                } else {
                    Column(
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center
                    ) {
                        Text(
                            text = stringResource(R.string.doc_scanner_camera_permission_rationale),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                        Spacer(modifier = Modifier.height(12.dp))
                        Button(
                            onClick = { permissionLauncher.launch(Manifest.permission.CAMERA) },
                            modifier = Modifier.testTag("scanner_grant_camera_button")
                        ) {
                            Text(text = stringResource(R.string.doc_scanner_grant_camera))
                        }
                    }
                }

                statusBanner?.let { banner ->
                    Surface(
                        modifier = Modifier
                            .align(Alignment.BottomCenter)
                            .padding(12.dp),
                        shape = RoundedCornerShape(12.dp),
                        color = Color(0xCC0B0F17)
                    ) {
                        Text(
                            text = banner,
                            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                            style = MaterialTheme.typography.labelMedium,
                            color = Color(0xFF10B981)
                        )
                    }
                }
            }

            // Contrast / Filter Mode Chips
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth()
            ) {
                itemsIndexed(ScanFilterMode.entries) { _, mode ->
                    FilterChip(
                        selected = selectedFilter == mode,
                        onClick = { selectedFilter = mode },
                        label = { Text(mode.label) },
                        colors = FilterChipDefaults.filterChipColors(
                            selectedContainerColor = Color(0x3338BDF8),
                            selectedLabelColor = Color(0xFF38BDF8)
                        ),
                        modifier = Modifier.testTag("scanner_filter_${mode.name.lowercase()}")
                    )
                }
            }

            // Multi-Page Thumbnail Strip
            if (scannedPages.isNotEmpty()) {
                LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    itemsIndexed(scannedPages) { index, pageBmp ->
                        Box(
                            modifier = Modifier
                                .size(width = 64.dp, height = 84.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .border(1.dp, Color(0xFF38BDF8), RoundedCornerShape(10.dp))
                        ) {
                            Image(
                                bitmap = pageBmp.asImageBitmap(),
                                contentDescription = "Scanned page ${index + 1}",
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.fillMaxSize()
                            )
                            IconButton(
                                onClick = {
                                    val removed = scannedPages.removeAt(index)
                                    if (!removed.isRecycled) removed.recycle()
                                },
                                modifier = Modifier
                                    .align(Alignment.TopEnd)
                                    .testTag("scanner_remove_page_$index")
                            ) {
                                Icon(
                                    imageVector = Icons.Default.Delete,
                                    contentDescription = "Remove page ${index + 1}",
                                    tint = Color(0xFFEF4444),
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                        }
                    }
                }
            }

            // Capture & Send Controls
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Button(
                    onClick = {
                        val capture = imageCaptureRef.value ?: return@Button
                        if (isCapturing || scannedPages.size >= maxPages) return@Button
                        isCapturing = true
                        statusBanner = "Capturing & rectifying perspective…"
                        val tempFile = File(scansDirectory, "raw_${scanId}_${scannedPages.size}.jpg")
                        val outputOptions = ImageCapture.OutputFileOptions.Builder(tempFile).build()
                        capture.takePicture(
                            outputOptions,
                            ContextCompat.getMainExecutor(context),
                            object : ImageCapture.OnImageSavedCallback {
                                override fun onImageSaved(outputFileResults: ImageCapture.OutputFileResults) {
                                    scope.launch {
                                        val processed = withContext(Dispatchers.Default) {
                                            val rawBmp = BitmapFactory.decodeFile(tempFile.absolutePath) ?: return@withContext null
                                            val quad = DocumentScanProcessor.detectDocumentQuad(rawBmp)
                                            detectedQuad = quad
                                            val cropped = DocumentScanProcessor.perspectiveCropBitmap(rawBmp, quad)
                                            val enhanced = DocumentScanProcessor.enhanceDocumentBitmap(cropped, selectedFilter)
                                            if (cropped !== enhanced) cropped.recycle()
                                            rawBmp.recycle()
                                            tempFile.delete()
                                            enhanced
                                        }
                                        if (processed != null) {
                                            scannedPages.add(processed)
                                            statusBanner = "Page ${scannedPages.size} ready (${selectedFilter.label})"
                                        } else {
                                            statusBanner = "Failed to decode captured frame"
                                        }
                                        isCapturing = false
                                    }
                                }

                                override fun onError(exception: ImageCaptureException) {
                                    statusBanner = exception.message ?: "Capture failed"
                                    isCapturing = false
                                }
                            }
                        )
                    },
                    enabled = hasCameraPermission && !isCapturing && !isExporting && scannedPages.size < maxPages,
                    shape = CircleShape,
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF38BDF8), contentColor = Color(0xFF0B0F17)),
                    modifier = Modifier
                        .height(52.dp)
                        .testTag("scanner_capture_button")
                ) {
                    Icon(imageVector = Icons.Default.CameraAlt, contentDescription = null)
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = stringResource(R.string.doc_scanner_capture_page),
                        fontWeight = FontWeight.SemiBold
                    )
                }

                Button(
                    onClick = {
                        if (scannedPages.isEmpty() || isExporting) return@Button
                        isExporting = true
                        statusBanner = "Building ${outputFormat.uppercase()} & streaming to Mac…"
                        scope.launch {
                            val artifact = withContext(Dispatchers.IO) {
                                if (outputFormat.equals("png", ignoreCase = true) && scannedPages.size == 1) {
                                    val outFile = File(scansDirectory, "DroidLink_Scan_${scanId.take(8)}.png")
                                    DocumentScanProcessor.exportPng(scannedPages.first(), outFile)
                                } else {
                                    val outFile = File(scansDirectory, "DroidLink_Scan_${scanId.take(8)}.pdf")
                                    DocumentScanProcessor.assembleMultiPagePdf(scannedPages.toList(), outFile)
                                }
                            }
                            isExporting = false
                            onExportCompleted(artifact)
                        }
                    },
                    enabled = scannedPages.isNotEmpty() && !isExporting,
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF10B981), contentColor = Color(0xFF0B0F17)),
                    modifier = Modifier
                        .height(52.dp)
                        .testTag("scanner_send_to_mac_button")
                ) {
                    Icon(imageVector = Icons.Default.Check, contentDescription = null)
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = stringResource(R.string.doc_scanner_send_to_mac),
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }
    }
}
