// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.scanner

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas as AndroidCanvas
import android.graphics.Color as AndroidColor
import android.graphics.pdf.PdfRenderer
import android.os.Bundle
import android.os.ParcelFileDescriptor
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Draw
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilterChip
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
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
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
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import com.droidlink.app.protocol.PdfMarkupAnnotationItem
import com.macconnect.app.MacConnectApplication
import com.macconnect.app.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

private val MarkupObsidianColorScheme = darkColorScheme(
    primary = Color(0xFF38BDF8),
    secondary = Color(0xFF10B981),
    background = Color(0xFF0B0F17),
    surface = Color(0xFF131A26),
    surfaceVariant = Color(0xFF1E293B),
    onBackground = Color(0xFFF8FAFC),
    onSurface = Color(0xFFF8FAFC)
)

private enum class MarkupTool(val wireKind: String, val label: String, val colorHex: String, val strokeWidth: Double) {
    SIGNATURE("signature", "Sign Ink", "#0F172A", 3.5),
    BLUE_PEN("ink", "Blue Pen", "#2563EB", 2.8),
    RED_PEN("ink", "Red Pen", "#EF4444", 2.8),
    HIGHLIGHTER("highlight", "Highlight", "#FACC15", 14.0)
}

/**
 * `[FEAT-7]` Live PDF & Image Markup / Signature Activity.
 * Accepts a PDF or image pushed from Mac, renders pages via `android.graphics.pdf.PdfRenderer`
 * or `BitmapFactory`, captures finger/stylus ink strokes on a Canvas overlay, flattens annotations,
 * and streams the updated file back in-place over mTLS.
 */
class PdfMarkupActivity : ComponentActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val documentId = intent.getStringExtra(EXTRA_DOCUMENT_ID) ?: UUID.randomUUID().toString()
        val filePath = intent.getStringExtra(EXTRA_FILE_PATH).orEmpty()
        val targetDeviceId = intent.getStringExtra(EXTRA_TARGET_DEVICE_ID).orEmpty()
        val scannerModule = MacConnectApplication.repository(this).v2Bridge.documentScanner
        val sourceFile = File(filePath)

        setContent {
            MaterialTheme(colorScheme = MarkupObsidianColorScheme) {
                PdfMarkupScreen(
                    documentId = documentId,
                    sourceFile = sourceFile,
                    scansDirectory = scannerModule.scansDirectory,
                    onFlattened = { artifact, annotationsByPage ->
                        scannerModule.completeMarkupAndSyncBack(
                            documentId = documentId,
                            targetDeviceId = targetDeviceId,
                            flattenedArtifact = artifact,
                            annotationsByPage = annotationsByPage
                        )
                        finish()
                    },
                    onClose = { finish() }
                )
            }
        }
    }

    companion object {
        const val EXTRA_DOCUMENT_ID = "extra_document_id"
        const val EXTRA_FILE_PATH = "extra_file_path"
        const val EXTRA_TARGET_DEVICE_ID = "extra_target_device_id"
        const val EXTRA_FILE_SHA256 = "extra_file_sha256"
    }
}

@Composable
private fun PdfMarkupScreen(
    documentId: String,
    sourceFile: File,
    scansDirectory: File,
    onFlattened: (ScannedDocumentArtifact, Map<Int, List<PdfMarkupAnnotationItem>>) -> Unit,
    onClose: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val isPdf = remember(sourceFile) { sourceFile.extension.equals("pdf", ignoreCase = true) }

    var pageCount by remember { mutableIntStateOf(1) }
    var currentPageIndex by remember { mutableIntStateOf(0) }
    var renderedPageBitmap by remember { mutableStateOf<Bitmap?>(null) }
    var selectedTool by remember { mutableStateOf(MarkupTool.SIGNATURE) }
    var canvasSize by remember { mutableStateOf(IntSize(1, 1)) }
    var isFlattening by remember { mutableStateOf(false) }
    var errorMessage by remember { mutableStateOf<String?>(null) }

    val annotationsByPage = remember { mutableStateMapOf<Int, MutableList<PdfMarkupAnnotationItem>>() }
    val activeStrokeNormPoints = remember { mutableStateListOf<Double>() }

    LaunchedEffect(sourceFile, currentPageIndex) {
        if (!sourceFile.exists()) {
            errorMessage = "Document file not found for markup."
            return@LaunchedEffect
        }
        val loaded = withContext(Dispatchers.IO) {
            if (isPdf) {
                runCatching {
                    ParcelFileDescriptor.open(sourceFile, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                        PdfRenderer(pfd).use { renderer ->
                            val total = renderer.pageCount.coerceAtLeast(1)
                            val idx = currentPageIndex.coerceIn(0, total - 1)
                            renderer.openPage(idx).use { page ->
                                val bmpW = (page.width * 2).coerceIn(480, 1800)
                                val bmpH = (page.height * 2).coerceIn(480, 2400)
                                val bmp = Bitmap.createBitmap(bmpW, bmpH, Bitmap.Config.ARGB_8888)
                                AndroidCanvas(bmp).drawColor(AndroidColor.WHITE)
                                page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                total to bmp
                            }
                        }
                    }
                }.getOrNull()
            } else {
                BitmapFactory.decodeFile(sourceFile.absolutePath)?.let { 1 to it }
            }
        }
        if (loaded != null) {
            pageCount = loaded.first
            renderedPageBitmap?.let { old -> if (!old.isRecycled) old.recycle() }
            renderedPageBitmap = loaded.second
            errorMessage = null
        } else {
            errorMessage = "Unable to render document page."
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            renderedPageBitmap?.let { if (!it.isRecycled) it.recycle() }
            renderedPageBitmap = null
        }
    }

    val currentPageAnnotations = annotationsByPage[currentPageIndex].orEmpty()

    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding()
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            // Header
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Icon(
                        imageVector = Icons.Default.Draw,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary
                    )
                    Column {
                        Text(
                            text = stringResource(R.string.pdf_markup_title),
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold
                        )
                        Text(
                            text = "${sourceFile.name} · Page ${currentPageIndex + 1}/$pageCount",
                            style = MaterialTheme.typography.bodySmall,
                            color = Color(0xFF94A3B8)
                        )
                    }
                }
                Row {
                    IconButton(
                        onClick = {
                            val list = annotationsByPage[currentPageIndex]
                            if (!list.isNullOrEmpty()) {
                                val updated = list.toMutableList().apply { removeAt(lastIndex) }
                                annotationsByPage[currentPageIndex] = updated
                            }
                        },
                        modifier = Modifier.testTag("markup_undo_button")
                    ) {
                        Icon(
                            imageVector = Icons.AutoMirrored.Filled.Undo,
                            contentDescription = stringResource(R.string.pdf_markup_undo)
                        )
                    }
                    IconButton(
                        onClick = onClose,
                        modifier = Modifier.testTag("markup_close_button")
                    ) {
                        Icon(
                            imageVector = Icons.Default.Close,
                            contentDescription = stringResource(R.string.pdf_markup_close)
                        )
                    }
                }
            }

            // Document Page + Interactive Ink Overlay
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
                    .clip(RoundedCornerShape(16.dp))
                    .background(Color.White)
                    .border(1.dp, MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(16.dp))
                    .onSizeChanged { canvasSize = it }
                    .pointerInput(currentPageIndex, selectedTool, canvasSize) {
                        detectDragGestures(
                            onDragStart = { start ->
                                activeStrokeNormPoints.clear()
                                val w = canvasSize.width.coerceAtLeast(1).toDouble()
                                val h = canvasSize.height.coerceAtLeast(1).toDouble()
                                activeStrokeNormPoints.add((start.x / w).coerceIn(0.0, 1.0))
                                activeStrokeNormPoints.add((start.y / h).coerceIn(0.0, 1.0))
                            },
                            onDrag = { change, _ ->
                                change.consume()
                                val w = canvasSize.width.coerceAtLeast(1).toDouble()
                                val h = canvasSize.height.coerceAtLeast(1).toDouble()
                                activeStrokeNormPoints.add((change.position.x / w).coerceIn(0.0, 1.0))
                                activeStrokeNormPoints.add((change.position.y / h).coerceIn(0.0, 1.0))
                            },
                            onDragEnd = {
                                if (activeStrokeNormPoints.size >= 4) {
                                    val newItem = PdfMarkupAnnotationItem(
                                        kind = selectedTool.wireKind,
                                        colorHex = selectedTool.colorHex,
                                        strokeWidth = selectedTool.strokeWidth,
                                        normPoints = activeStrokeNormPoints.toList()
                                    )
                                    val existing = annotationsByPage[currentPageIndex]?.toMutableList() ?: mutableListOf()
                                    existing.add(newItem)
                                    annotationsByPage[currentPageIndex] = existing
                                }
                                activeStrokeNormPoints.clear()
                            }
                        )
                    }
            ) {
                renderedPageBitmap?.let { bmp ->
                    Image(
                        bitmap = bmp.asImageBitmap(),
                        contentDescription = "Markup document page ${currentPageIndex + 1}",
                        contentScale = ContentScale.FillBounds,
                        modifier = Modifier.fillMaxSize()
                    )
                }

                Canvas(modifier = Modifier.fillMaxSize()) {
                    for (item in currentPageAnnotations) {
                        drawStrokeNormPoints(
                            normPoints = item.normPoints,
                            colorHex = item.colorHex,
                            strokeWidthPx = (item.strokeWidth.toFloat() * (size.width / 420f)).coerceIn(2f, 44f),
                            alpha = if (item.kind == "highlight") 0.35f else 1f
                        )
                    }
                    if (activeStrokeNormPoints.size >= 4) {
                        drawStrokeNormPoints(
                            normPoints = activeStrokeNormPoints,
                            colorHex = selectedTool.colorHex,
                            strokeWidthPx = (selectedTool.strokeWidth.toFloat() * (size.width / 420f)).coerceIn(2f, 44f),
                            alpha = if (selectedTool == MarkupTool.HIGHLIGHTER) 0.35f else 1f
                        )
                    }
                }

                errorMessage?.let { err ->
                    Text(
                        text = err,
                        color = Color(0xFFEF4444),
                        modifier = Modifier
                            .align(Alignment.Center)
                            .padding(16.dp)
                    )
                }
            }

            // Tool Bar
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                MarkupTool.entries.forEach { tool ->
                    FilterChip(
                        selected = selectedTool == tool,
                        onClick = { selectedTool = tool },
                        label = { Text(tool.label) },
                        modifier = Modifier.testTag("markup_tool_${tool.name.lowercase()}")
                    )
                }
            }

            // Page Switcher & Flatten Sync Button
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                if (pageCount > 1) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        IconButton(
                            onClick = { if (currentPageIndex > 0) currentPageIndex-- },
                            enabled = currentPageIndex > 0,
                            modifier = Modifier.testTag("markup_prev_page_button")
                        ) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Previous page")
                        }
                        Text("${currentPageIndex + 1} / $pageCount", style = MaterialTheme.typography.labelLarge)
                        IconButton(
                            onClick = { if (currentPageIndex < pageCount - 1) currentPageIndex++ },
                            enabled = currentPageIndex < pageCount - 1,
                            modifier = Modifier.testTag("markup_next_page_button")
                        ) {
                            Icon(Icons.AutoMirrored.Filled.ArrowForward, contentDescription = "Next page")
                        }
                    }
                } else {
                    Spacer(modifier = Modifier.width(8.dp))
                }

                Button(
                    onClick = {
                        if (isFlattening || !sourceFile.exists()) return@Button
                        isFlattening = true
                        val snapshotMap = annotationsByPage.mapValues { it.value.toList() }
                        scope.launch {
                            val artifact = withContext(Dispatchers.IO) {
                                if (isPdf) {
                                    val outFile = File(scansDirectory, "Signed_${sourceFile.nameWithoutExtension}_${documentId.take(6)}.pdf")
                                    DocumentScanProcessor.flattenMarkupOnPdf(sourceFile, outFile, snapshotMap)
                                } else {
                                    val outFile = File(scansDirectory, "Signed_${sourceFile.nameWithoutExtension}_${documentId.take(6)}.png")
                                    DocumentScanProcessor.flattenMarkupOnImage(sourceFile, outFile, snapshotMap[0].orEmpty())
                                }
                            }
                            isFlattening = false
                            onFlattened(artifact, snapshotMap)
                        }
                    },
                    enabled = !isFlattening && sourceFile.exists(),
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF10B981), contentColor = Color(0xFF0B0F17)),
                    modifier = Modifier
                        .height(50.dp)
                        .testTag("markup_sync_back_button")
                ) {
                    Icon(imageVector = Icons.Default.Check, contentDescription = null)
                    Spacer(modifier = Modifier.width(8.dp))
                    Text(
                        text = stringResource(R.string.pdf_markup_sync_back),
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }
    }
}

private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawStrokeNormPoints(
    normPoints: List<Double>,
    colorHex: String,
    strokeWidthPx: Float,
    alpha: Float
) {
    if (normPoints.size < 4) return
    val parsedColor = runCatching { Color(AndroidColor.parseColor(colorHex)) }.getOrDefault(Color(0xFF0F172A))
    val path = Path()
    path.moveTo(
        (normPoints[0].toFloat().coerceIn(0f, 1f)) * size.width,
        (normPoints[1].toFloat().coerceIn(0f, 1f)) * size.height
    )
    var i = 2
    while (i + 1 < normPoints.size) {
        val pt = Offset(
            (normPoints[i].toFloat().coerceIn(0f, 1f)) * size.width,
            (normPoints[i + 1].toFloat().coerceIn(0f, 1f)) * size.height
        )
        path.lineTo(pt.x, pt.y)
        i += 2
    }
    drawPath(
        path = path,
        color = parsedColor.copy(alpha = alpha),
        style = Stroke(width = strokeWidthPx, cap = StrokeCap.Round, join = StrokeJoin.Round)
    )
}
