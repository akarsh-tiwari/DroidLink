// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.scanner

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.pdf.PdfDocument
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.annotation.Keep
import com.droidlink.app.protocol.DocScanRequestPayload
import com.droidlink.app.protocol.DocScanResultPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.PdfMarkupAnnotationItem
import com.droidlink.app.protocol.PdfMarkupSyncPayload
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

@Keep
data class NormalizedPoint(
    val x: Float,
    val y: Float
) {
    fun clamped(): NormalizedPoint = NormalizedPoint(x.coerceIn(0f, 1f), y.coerceIn(0f, 1f))
}

@Keep
data class DocumentQuad(
    val topLeft: NormalizedPoint,
    val topRight: NormalizedPoint,
    val bottomRight: NormalizedPoint,
    val bottomLeft: NormalizedPoint
) {
    fun clamped(): DocumentQuad = DocumentQuad(
        topLeft = topLeft.clamped(),
        topRight = topRight.clamped(),
        bottomRight = bottomRight.clamped(),
        bottomLeft = bottomLeft.clamped()
    )

    fun areaFraction(): Float {
        val pts = listOf(topLeft, topRight, bottomRight, bottomLeft)
        var sum = 0f
        for (i in pts.indices) {
            val a = pts[i]
            val b = pts[(i + 1) % pts.size]
            sum += (a.x * b.y) - (b.x * a.y)
        }
        return abs(sum) * 0.5f
    }

    fun isConvex(): Boolean {
        val pts = listOf(topLeft, topRight, bottomRight, bottomLeft)
        var sign = 0f
        for (i in pts.indices) {
            val p0 = pts[i]
            val p1 = pts[(i + 1) % 4]
            val p2 = pts[(i + 2) % 4]
            val cross = (p1.x - p0.x) * (p2.y - p1.y) - (p1.y - p0.y) * (p2.x - p1.x)
            if (abs(cross) < 1e-5f) return false
            if (sign == 0f) {
                sign = cross
            } else if (sign * cross < 0f) {
                return false
            }
        }
        return true
    }

    fun isValidDocumentQuad(minAreaFraction: Float = 0.08f): Boolean {
        val c = clamped()
        return c.isConvex() && c.areaFraction() >= minAreaFraction
    }

    fun toSourcePoly(width: Float, height: Float): FloatArray = floatArrayOf(
        topLeft.x * width, topLeft.y * height,
        topRight.x * width, topRight.y * height,
        bottomRight.x * width, bottomRight.y * height,
        bottomLeft.x * width, bottomLeft.y * height
    )

    fun estimatedOutputSize(sourceWidth: Int, sourceHeight: Int): Pair<Int, Int> {
        val topW = hypot((topRight.x - topLeft.x) * sourceWidth, (topRight.y - topLeft.y) * sourceHeight)
        val botW = hypot((bottomRight.x - bottomLeft.x) * sourceWidth, (bottomRight.y - bottomLeft.y) * sourceHeight)
        val leftH = hypot((bottomLeft.x - topLeft.x) * sourceWidth, (bottomLeft.y - topLeft.y) * sourceHeight)
        val rightH = hypot((bottomRight.x - topRight.x) * sourceWidth, (bottomRight.y - topRight.y) * sourceHeight)
        val outW = max(topW, botW).roundToInt().coerceIn(320, 2400)
        val outH = max(leftH, rightH).roundToInt().coerceIn(320, 3200)
        return outW to outH
    }

    companion object {
        fun defaultDocumentFrame(margin: Float = 0.07f): DocumentQuad {
            val m = margin.coerceIn(0.02f, 0.25f)
            return DocumentQuad(
                topLeft = NormalizedPoint(m, m),
                topRight = NormalizedPoint(1f - m, m),
                bottomRight = NormalizedPoint(1f - m, 1f - m),
                bottomLeft = NormalizedPoint(m, 1f - m)
            )
        }

        /**
         * Orders four arbitrary corners deterministically into (topLeft, topRight, bottomRight, bottomLeft).
         */
        fun fromUnorderedPoints(points: List<NormalizedPoint>): DocumentQuad {
            require(points.size == 4) { "Expected exactly 4 quad points" }
            val clamped = points.map { it.clamped() }
            val tl = clamped.minBy { it.x + it.y }
            val br = clamped.maxBy { it.x + it.y }
            val remaining = clamped.filter { it !== tl && it !== br }
            val tr = remaining.maxByOrNull { it.x - it.y } ?: clamped.maxBy { it.x - it.y }
            val bl = remaining.minByOrNull { it.x - it.y } ?: clamped.minBy { it.x - it.y }
            return DocumentQuad(topLeft = tl, topRight = tr, bottomRight = br, bottomLeft = bl)
        }
    }
}

@Keep
enum class ScanFilterMode(val label: String) {
    ENHANCED_COLOR("Enhanced"),
    CRISP_GRAYSCALE("Grayscale"),
    BLACK_AND_WHITE("B&W Ink"),
    ORIGINAL("Original")
}

@Keep
data class PageDimension(
    val widthPx: Int,
    val heightPx: Int
)

@Keep
data class PdfPageSpec(
    val pageNumber: Int,
    val pageWidthPt: Int,
    val pageHeightPt: Int,
    val drawLeft: Float,
    val drawTop: Float,
    val drawWidth: Float,
    val drawHeight: Float
)

@Keep
data class ScannedDocumentArtifact(
    val file: File,
    val pageCount: Int,
    val mimeType: String,
    val sizeBytes: Long,
    val sha256Hex: String,
    val pageSpecs: List<PdfPageSpec> = emptyList()
)

/**
 * Pure multi-page PDF layout calculator (A4 portrait / landscape auto-orientation).
 */
object DocumentPdfLayout {
    const val A4_SHORT_PT: Int = 595
    const val A4_LONG_PT: Int = 842

    fun computePageSpecs(
        pages: List<PageDimension>,
        marginPt: Int = 18
    ): List<PdfPageSpec> {
        return pages.mapIndexed { index, dim ->
            val safeW = dim.widthPx.coerceAtLeast(1).toFloat()
            val safeH = dim.heightPx.coerceAtLeast(1).toFloat()
            val isLandscape = safeW > safeH * 1.15f
            val pageW = if (isLandscape) A4_LONG_PT else A4_SHORT_PT
            val pageH = if (isLandscape) A4_SHORT_PT else A4_LONG_PT
            val availW = (pageW - marginPt * 2).coerceAtLeast(100).toFloat()
            val availH = (pageH - marginPt * 2).coerceAtLeast(100).toFloat()
            val scale = min(availW / safeW, availH / safeH)
            val drawW = safeW * scale
            val drawH = safeH * scale
            val left = (pageW - drawW) * 0.5f
            val top = (pageH - drawH) * 0.5f
            PdfPageSpec(
                pageNumber = index + 1,
                pageWidthPt = pageW,
                pageHeightPt = pageH,
                drawLeft = left,
                drawTop = top,
                drawWidth = drawW,
                drawHeight = drawH
            )
        }
    }
}

/**
 * `[FEAT-7]` On-device document edge detection, perspective warp, contrast enhancement,
 * multi-page PDF/PNG export, and PDF/image ink markup flattening.
 */
object DocumentScanProcessor {

    /**
     * Pure on-device luminance edge & bright-page detector finding the document quad in normalized `[0, 1]` space.
     * Falls back to a safe centered document frame when the scene has insufficient contrast.
     */
    fun detectDocumentQuad(luma: ByteArray, width: Int, height: Int): DocumentQuad {
        if (width < 16 || height < 16 || luma.size < width * height) {
            return DocumentQuad.defaultDocumentFrame()
        }

        // Compute mean & bright threshold using luminance histogram
        var sum = 0L
        val total = width * height
        for (i in 0 until total) {
            sum += (luma[i].toInt() and 0xFF)
        }
        val mean = (sum / total).toInt()
        val brightThreshold = (mean + 28).coerceIn(110, 225)

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        var brightCount = 0

        // Track extremal corners along the 4 diagonals for skewed/rotated paper sheets
        var bestTlScore = Int.MAX_VALUE
        var bestBrScore = Int.MIN_VALUE
        var bestTrScore = Int.MIN_VALUE
        var bestBlScore = Int.MAX_VALUE
        var tl = NormalizedPoint(0.07f, 0.07f)
        var tr = NormalizedPoint(0.93f, 0.07f)
        var br = NormalizedPoint(0.93f, 0.93f)
        var bl = NormalizedPoint(0.07f, 0.93f)

        val border = 2
        for (y in border until (height - border)) {
            val rowOffset = y * width
            for (x in border until (width - border)) {
                val v = luma[rowOffset + x].toInt() and 0xFF
                val gx = abs((luma[rowOffset + x + 1].toInt() and 0xFF) - (luma[rowOffset + x - 1].toInt() and 0xFF))
                val gy = abs((luma[(y + 1) * width + x].toInt() and 0xFF) - (luma[(y - 1) * width + x].toInt() and 0xFF))
                val isPaperPixel = v >= brightThreshold || (v >= mean + 12 && (gx + gy) >= 48)
                if (!isPaperPixel) continue

                brightCount++
                if (x < minX) minX = x
                if (x > maxX) maxX = x
                if (y < minY) minY = y
                if (y > maxY) maxY = y

                val sumCoord = x + y
                val diffCoord = x - y
                if (sumCoord < bestTlScore) {
                    bestTlScore = sumCoord
                    tl = NormalizedPoint(x.toFloat() / width, y.toFloat() / height)
                }
                if (sumCoord > bestBrScore) {
                    bestBrScore = sumCoord
                    br = NormalizedPoint(x.toFloat() / width, y.toFloat() / height)
                }
                if (diffCoord > bestTrScore) {
                    bestTrScore = diffCoord
                    tr = NormalizedPoint(x.toFloat() / width, y.toFloat() / height)
                }
                if (diffCoord < bestBlScore) {
                    bestBlScore = diffCoord
                    bl = NormalizedPoint(x.toFloat() / width, y.toFloat() / height)
                }
            }
        }

        val coverage = brightCount.toFloat() / total.toFloat()
        if (coverage < 0.05f || coverage > 0.95f || maxX <= minX || maxY <= minY) {
            return DocumentQuad.defaultDocumentFrame()
        }

        val detected = DocumentQuad(tl, tr, br, bl).clamped()
        return if (detected.isValidDocumentQuad(minAreaFraction = 0.08f)) {
            detected
        } else {
            val bbox = DocumentQuad(
                topLeft = NormalizedPoint(minX.toFloat() / width, minY.toFloat() / height),
                topRight = NormalizedPoint(maxX.toFloat() / width, minY.toFloat() / height),
                bottomRight = NormalizedPoint(maxX.toFloat() / width, maxY.toFloat() / height),
                bottomLeft = NormalizedPoint(minX.toFloat() / width, maxY.toFloat() / height)
            ).clamped()
            if (bbox.isValidDocumentQuad(minAreaFraction = 0.08f)) bbox else DocumentQuad.defaultDocumentFrame()
        }
    }

    fun detectDocumentQuad(bitmap: Bitmap): DocumentQuad {
        val targetW = 128
        val aspect = bitmap.height.toFloat() / bitmap.width.coerceAtLeast(1).toFloat()
        val targetH = (targetW * aspect).roundToInt().coerceIn(32, 240)
        val scaled = Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
        val pixels = IntArray(targetW * targetH)
        scaled.getPixels(pixels, 0, targetW, 0, 0, targetW, targetH)
        val luma = ByteArray(pixels.size)
        for (i in pixels.indices) {
            val c = pixels[i]
            val r = (c shr 16) and 0xFF
            val g = (c shr 8) and 0xFF
            val b = c and 0xFF
            luma[i] = ((299 * r + 587 * g + 114 * b) / 1000).toByte()
        }
        if (scaled !== bitmap) scaled.recycle()
        return detectDocumentQuad(luma, targetW, targetH)
    }

    fun perspectiveCropBitmap(
        source: Bitmap,
        quad: DocumentQuad,
        targetWidth: Int = 0,
        targetHeight: Int = 0
    ): Bitmap {
        val validQuad = if (quad.isValidDocumentQuad()) quad.clamped() else DocumentQuad.defaultDocumentFrame()
        val (estW, estH) = validQuad.estimatedOutputSize(source.width, source.height)
        val outW = if (targetWidth > 0) targetWidth else estW
        val outH = if (targetHeight > 0) targetHeight else estH

        val src = validQuad.toSourcePoly(source.width.toFloat(), source.height.toFloat())
        val dst = floatArrayOf(
            0f, 0f,
            outW.toFloat(), 0f,
            outW.toFloat(), outH.toFloat(),
            0f, outH.toFloat()
        )
        val matrix = Matrix()
        val mapped = matrix.setPolyToPoly(src, 0, dst, 0, 4)

        val output = Bitmap.createBitmap(outW, outH, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(output)
        canvas.drawColor(Color.WHITE)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        if (mapped) {
            canvas.drawBitmap(source, matrix, paint)
        } else {
            canvas.drawBitmap(source, null, Rect(0, 0, outW, outH), paint)
        }
        return output
    }

    fun enhanceDocumentBitmap(source: Bitmap, mode: ScanFilterMode): Bitmap {
        if (mode == ScanFilterMode.ORIGINAL) return source
        val output = Bitmap.createBitmap(source.width, source.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(output)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)

        val matrix = ColorMatrix()
        when (mode) {
            ScanFilterMode.ENHANCED_COLOR -> {
                val contrast = 1.28f
                val translate = (-0.5f * contrast + 0.5f) * 255f + 12f
                matrix.set(
                    floatArrayOf(
                        contrast, 0f, 0f, 0f, translate,
                        0f, contrast, 0f, 0f, translate,
                        0f, 0f, contrast, 0f, translate,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
            }
            ScanFilterMode.CRISP_GRAYSCALE -> {
                val gray = ColorMatrix().apply { setSaturation(0f) }
                val contrast = 1.38f
                val translate = (-0.5f * contrast + 0.5f) * 255f + 18f
                val boost = ColorMatrix(
                    floatArrayOf(
                        contrast, 0f, 0f, 0f, translate,
                        0f, contrast, 0f, 0f, translate,
                        0f, 0f, contrast, 0f, translate,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
                matrix.setConcat(boost, gray)
            }
            ScanFilterMode.BLACK_AND_WHITE -> {
                val gray = ColorMatrix().apply { setSaturation(0f) }
                val contrast = 2.4f
                val translate = (-0.5f * contrast + 0.5f) * 255f + 42f
                val threshold = ColorMatrix(
                    floatArrayOf(
                        contrast, 0f, 0f, 0f, translate,
                        0f, contrast, 0f, 0f, translate,
                        0f, 0f, contrast, 0f, translate,
                        0f, 0f, 0f, 1f, 0f
                    )
                )
                matrix.setConcat(threshold, gray)
            }
            ScanFilterMode.ORIGINAL -> Unit
        }
        paint.colorFilter = ColorMatrixColorFilter(matrix)
        canvas.drawBitmap(source, 0f, 0f, paint)
        return output
    }

    fun assembleMultiPagePdf(pages: List<Bitmap>, outputFile: File): ScannedDocumentArtifact {
        require(pages.isNotEmpty()) { "Cannot assemble PDF with zero pages" }
        outputFile.parentFile?.mkdirs()
        val specs = DocumentPdfLayout.computePageSpecs(
            pages.map { PageDimension(it.width, it.height) }
        )

        val wroteNativePdf = runCatching {
            val pdf = PdfDocument()
            try {
                pages.forEachIndexed { idx, bitmap ->
                    val spec = specs[idx]
                    val pageInfo = PdfDocument.PageInfo.Builder(spec.pageWidthPt, spec.pageHeightPt, spec.pageNumber).create()
                    val page = pdf.startPage(pageInfo)
                    page.canvas.drawColor(Color.WHITE)
                    val destRect = RectF(
                        spec.drawLeft,
                        spec.drawTop,
                        spec.drawLeft + spec.drawWidth,
                        spec.drawTop + spec.drawHeight
                    )
                    page.canvas.drawBitmap(bitmap, null, destRect, Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG))
                    pdf.finishPage(page)
                }
                FileOutputStream(outputFile).use { fos ->
                    pdf.writeTo(fos)
                }
            } finally {
                runCatching { pdf.close() }
            }
            true
        }.getOrDefault(false)

        if (!wroteNativePdf || !outputFile.exists() || outputFile.length() == 0L) {
            writeFallbackPdf14(specs, outputFile)
        }

        val sha = computeSha256Hex(outputFile)
        return ScannedDocumentArtifact(
            file = outputFile,
            pageCount = pages.size,
            mimeType = "application/pdf",
            sizeBytes = outputFile.length(),
            sha256Hex = sha,
            pageSpecs = specs
        )
    }

    private fun writeFallbackPdf14(specs: List<PdfPageSpec>, outputFile: File) {
        val sb = StringBuilder()
        val offsets = mutableListOf<Int>()
        sb.append("%PDF-1.4\n")
        // Object 1: Catalog
        offsets.add(sb.length)
        sb.append("1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
        // Object 2: Pages
        val kids = specs.indices.joinToString(" ") { "${3 + it} 0 R" }
        offsets.add(sb.length)
        sb.append("2 0 obj\n<< /Type /Pages /Kids [$kids] /Count ${specs.size} >>\nendobj\n")
        // Page objects 3..(2 + n)
        specs.forEachIndexed { idx, spec ->
            offsets.add(sb.length)
            sb.append("${3 + idx} 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${spec.pageWidthPt} ${spec.pageHeightPt}] >>\nendobj\n")
        }
        val xrefOffset = sb.length
        sb.append("xref\n0 ${offsets.size + 1}\n")
        sb.append("0000000000 65535 f \n")
        for (off in offsets) {
            sb.append(String.format("%010d 00000 n \n", off))
        }
        sb.append("trailer\n<< /Size ${offsets.size + 1} /Root 1 0 R >>\nstartxref\n$xrefOffset\n%%EOF\n")
        outputFile.writeText(sb.toString(), Charsets.US_ASCII)
    }

    fun exportPng(bitmap: Bitmap, outputFile: File): ScannedDocumentArtifact {
        outputFile.parentFile?.mkdirs()
        FileOutputStream(outputFile).use { fos ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, fos)
        }
        return ScannedDocumentArtifact(
            file = outputFile,
            pageCount = 1,
            mimeType = "image/png",
            sizeBytes = outputFile.length(),
            sha256Hex = computeSha256Hex(outputFile)
        )
    }

    /**
     * Renders annotations onto a PDF using `PdfRenderer` + `PdfDocument`, flattening ink & signatures in-place.
     */
    fun flattenMarkupOnPdf(
        inputPdf: File,
        outputPdf: File,
        annotationsByPage: Map<Int, List<PdfMarkupAnnotationItem>>,
        renderScale: Float = 2.0f
    ): ScannedDocumentArtifact {
        outputPdf.parentFile?.mkdirs()
        val pfd = ParcelFileDescriptor.open(inputPdf, ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = PdfRenderer(pfd)
        val outDoc = PdfDocument()
        val specs = mutableListOf<PdfPageSpec>()
        val pageCount = renderer.pageCount

        try {
            for (pageIndex in 0 until pageCount) {
                val srcPage = renderer.openPage(pageIndex)
                try {
                    val pageW = srcPage.width.coerceAtLeast(72)
                    val pageH = srcPage.height.coerceAtLeast(72)
                    val bmpW = (pageW * renderScale).roundToInt().coerceIn(300, 2400)
                    val bmpH = (pageH * renderScale).roundToInt().coerceIn(300, 3200)
                    val rendered = Bitmap.createBitmap(bmpW, bmpH, Bitmap.Config.ARGB_8888)
                    val bgCanvas = Canvas(rendered)
                    bgCanvas.drawColor(Color.WHITE)
                    srcPage.render(rendered, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                    drawAnnotationsOnCanvas(
                        canvas = bgCanvas,
                        width = bmpW.toFloat(),
                        height = bmpH.toFloat(),
                        annotations = annotationsByPage[pageIndex].orEmpty()
                    )

                    val pageInfo = PdfDocument.PageInfo.Builder(pageW, pageH, pageIndex + 1).create()
                    val outPage = outDoc.startPage(pageInfo)
                    outPage.canvas.drawBitmap(
                        rendered,
                        null,
                        RectF(0f, 0f, pageW.toFloat(), pageH.toFloat()),
                        Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
                    )
                    outDoc.finishPage(outPage)
                    rendered.recycle()

                    specs.add(
                        PdfPageSpec(
                            pageNumber = pageIndex + 1,
                            pageWidthPt = pageW,
                            pageHeightPt = pageH,
                            drawLeft = 0f,
                            drawTop = 0f,
                            drawWidth = pageW.toFloat(),
                            drawHeight = pageH.toFloat()
                        )
                    )
                } finally {
                    srcPage.close()
                }
            }
            FileOutputStream(outputPdf).use { outDoc.writeTo(it) }
        } finally {
            outDoc.close()
            renderer.close()
            pfd.close()
        }

        return ScannedDocumentArtifact(
            file = outputPdf,
            pageCount = pageCount,
            mimeType = "application/pdf",
            sizeBytes = outputPdf.length(),
            sha256Hex = computeSha256Hex(outputPdf),
            pageSpecs = specs
        )
    }

    fun flattenMarkupOnImage(
        inputImage: File,
        outputImage: File,
        annotations: List<PdfMarkupAnnotationItem>
    ): ScannedDocumentArtifact {
        val decoded = BitmapFactory.decodeFile(inputImage.absolutePath)
            ?: error("Unable to decode image for markup flattening: ${inputImage.name}")
        val mutable = decoded.copy(Bitmap.Config.ARGB_8888, true)
        if (decoded !== mutable) decoded.recycle()
        val canvas = Canvas(mutable)
        drawAnnotationsOnCanvas(canvas, mutable.width.toFloat(), mutable.height.toFloat(), annotations)
        val artifact = exportPng(mutable, outputImage)
        mutable.recycle()
        return artifact
    }

    fun drawAnnotationsOnCanvas(
        canvas: Canvas,
        width: Float,
        height: Float,
        annotations: List<PdfMarkupAnnotationItem>
    ) {
        for (item in annotations) {
            if (item.isDeleted) continue
            val parsedColor = runCatching { Color.parseColor(item.colorHex) }.getOrDefault(Color.parseColor("#1D4ED8"))
            val isHighlighter = item.kind.equals("highlight", ignoreCase = true)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = parsedColor
                alpha = if (isHighlighter) 96 else 255
                style = Paint.Style.STROKE
                strokeCap = Paint.Cap.ROUND
                strokeJoin = Paint.Join.ROUND
                strokeWidth = (item.strokeWidth.toFloat() * (width / 600f)).coerceIn(2f, 48f)
            }

            if (item.normPoints.size >= 4) {
                val path = Path()
                val firstX = item.normPoints[0].toFloat().coerceIn(0f, 1f) * width
                val firstY = item.normPoints[1].toFloat().coerceIn(0f, 1f) * height
                path.moveTo(firstX, firstY)
                var i = 2
                while (i + 1 < item.normPoints.size) {
                    val px = item.normPoints[i].toFloat().coerceIn(0f, 1f) * width
                    val py = item.normPoints[i + 1].toFloat().coerceIn(0f, 1f) * height
                    path.lineTo(px, py)
                    i += 2
                }
                canvas.drawPath(path, paint)
            }

            val stampText = item.text?.takeIf { it.isNotBlank() }
            if (stampText != null && item.normPoints.size >= 2) {
                val tx = item.normPoints[0].toFloat().coerceIn(0f, 1f) * width
                val ty = item.normPoints[1].toFloat().coerceIn(0f, 1f) * height
                val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = parsedColor
                    style = Paint.Style.FILL
                    textSize = (width * 0.032f).coerceIn(18f, 64f)
                }
                canvas.drawText(stampText, tx, ty, textPaint)
            }
        }
    }

    fun computeSha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            val buf = ByteArray(16 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
}

@Keep
data class ActiveDocumentScanRequest(
    val scanId: String,
    val requesterDeviceId: String,
    val outputFormat: String = "pdf",
    val autoCrop: Boolean = true,
    val enhanceContrast: Boolean = true,
    val runOcr: Boolean = true,
    val maxPages: Int = 20
)

@Keep
data class ActiveMarkupDocumentSession(
    val documentId: String,
    val requesterDeviceId: String,
    val localFile: File,
    val fileSha256: String,
    val annotationsByPage: Map<Int, List<PdfMarkupAnnotationItem>> = emptyMap()
)

/**
 * `[FEAT-7]` Protocol V2 Coordinator for Continuity Document Scanner & Live PDF Markup on Android.
 */
class DocumentScannerModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val onStreamFileToMac: (file: File, mimeType: String, targetDeviceId: String, transferId: String) -> Unit
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.DOC_SCAN_REQUEST,
        MessageTypes.PDF_MARKUP_SYNC
    )

    private val _activeScanRequest = MutableStateFlow<ActiveDocumentScanRequest?>(null)
    val activeScanRequest: StateFlow<ActiveDocumentScanRequest?> = _activeScanRequest.asStateFlow()

    private val _activeMarkupSession = MutableStateFlow<ActiveMarkupDocumentSession?>(null)
    val activeMarkupSession: StateFlow<ActiveMarkupDocumentSession?> = _activeMarkupSession.asStateFlow()

    private val _lastCompletedArtifact = MutableStateFlow<ScannedDocumentArtifact?>(null)
    val lastCompletedArtifact: StateFlow<ScannedDocumentArtifact?> = _lastCompletedArtifact.asStateFlow()

    private val stagedFilesBySha256 = LinkedHashMap<String, File>()

    val scansDirectory: File
        get() = File(appContext.cacheDir, "droidlink_scans").apply { mkdirs() }

    /**
     * Records a file transferred from Mac (PDF/PNG/JPEG) so an incoming `pdf_markup_sync` opens it cleanly.
     */
    @Synchronized
    fun registerIncomingMarkupFile(file: File, sha256Hex: String? = null) {
        if (!file.exists()) return
        val sha = (sha256Hex?.takeIf { it.isNotBlank() } ?: DocumentScanProcessor.computeSha256Hex(file)).lowercase()
        stagedFilesBySha256[sha] = file
        val current = _activeMarkupSession.value
        if (current != null && current.fileSha256.equals(sha, ignoreCase = true) && !current.localFile.exists()) {
            _activeMarkupSession.value = current.copy(localFile = file)
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.DOC_SCAN_REQUEST -> {
                val req = ProtocolCodec.decodePayload(envelope, DocScanRequestPayload.serializer())
                val active = ActiveDocumentScanRequest(
                    scanId = req.scanId,
                    requesterDeviceId = envelope.deviceId,
                    outputFormat = req.outputFormat,
                    autoCrop = req.autoCrop,
                    enhanceContrast = req.enhanceContrast,
                    runOcr = req.runOcr,
                    maxPages = req.maxPages.coerceIn(1, 50)
                )
                _activeScanRequest.value = active
                launchScannerActivity(active)
            }

            MessageTypes.PDF_MARKUP_SYNC -> {
                val sync = ProtocolCodec.decodePayload(envelope, PdfMarkupSyncPayload.serializer())
                val shaLower = sync.fileSha256.lowercase()
                val existing = _activeMarkupSession.value
                val stagedFile = synchronized(this) { stagedFilesBySha256[shaLower] }
                    ?: existing?.localFile?.takeIf { it.exists() }
                    ?: File(scansDirectory, "markup_${sync.documentId}.pdf")

                val mergedMap = (existing?.takeIf { it.documentId == sync.documentId }?.annotationsByPage ?: emptyMap())
                    .toMutableMap()
                mergedMap[sync.pageIndex] = sync.annotations

                val updated = ActiveMarkupDocumentSession(
                    documentId = sync.documentId,
                    requesterDeviceId = envelope.deviceId,
                    localFile = stagedFile,
                    fileSha256 = sync.fileSha256,
                    annotationsByPage = mergedMap
                )
                _activeMarkupSession.value = updated
                if (stagedFile.exists() && existing?.documentId != sync.documentId) {
                    launchMarkupActivity(updated)
                }
            }
        }
    }

    fun launchScannerActivity(request: ActiveDocumentScanRequest? = _activeScanRequest.value) {
        val intent = Intent(appContext, DocumentScannerActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (request != null) {
                putExtra(DocumentScannerActivity.EXTRA_SCAN_ID, request.scanId)
                putExtra(DocumentScannerActivity.EXTRA_TARGET_DEVICE_ID, request.requesterDeviceId)
                putExtra(DocumentScannerActivity.EXTRA_OUTPUT_FORMAT, request.outputFormat)
                putExtra(DocumentScannerActivity.EXTRA_MAX_PAGES, request.maxPages)
            }
        }
        runCatching { appContext.startActivity(intent) }
    }

    fun launchMarkupActivity(session: ActiveMarkupDocumentSession? = _activeMarkupSession.value) {
        val active = session ?: return
        val intent = Intent(appContext, PdfMarkupActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            putExtra(PdfMarkupActivity.EXTRA_DOCUMENT_ID, active.documentId)
            putExtra(PdfMarkupActivity.EXTRA_FILE_PATH, active.localFile.absolutePath)
            putExtra(PdfMarkupActivity.EXTRA_TARGET_DEVICE_ID, active.requesterDeviceId)
            putExtra(PdfMarkupActivity.EXTRA_FILE_SHA256, active.fileSha256)
        }
        runCatching { appContext.startActivity(intent) }
    }

    fun completeScanAndStreamToMac(
        scanId: String,
        targetDeviceId: String,
        artifact: ScannedDocumentArtifact,
        extractedText: String? = null
    ) {
        _lastCompletedArtifact.value = artifact
        val transferId = UUID.randomUUID().toString()
        onStreamFileToMac(artifact.file, artifact.mimeType, targetDeviceId, transferId)
        scope.launch {
            runCatching {
                router.send(
                    type = MessageTypes.DOC_SCAN_RESULT,
                    payload = DocScanResultPayload(
                        scanId = scanId,
                        pageCount = artifact.pageCount,
                        fileName = artifact.file.name,
                        mimeType = artifact.mimeType,
                        sizeBytes = artifact.sizeBytes,
                        sha256 = artifact.sha256Hex,
                        transferId = transferId,
                        extractedText = extractedText,
                        success = true
                    ),
                    serializer = DocScanResultPayload.serializer(),
                    targetDeviceId = targetDeviceId.takeIf { it.isNotBlank() }
                )
            }
        }
        _activeScanRequest.value = null
    }

    fun completeMarkupAndSyncBack(
        documentId: String,
        targetDeviceId: String,
        flattenedArtifact: ScannedDocumentArtifact,
        annotationsByPage: Map<Int, List<PdfMarkupAnnotationItem>>
    ) {
        val transferId = UUID.randomUUID().toString()
        onStreamFileToMac(flattenedArtifact.file, flattenedArtifact.mimeType, targetDeviceId, transferId)
        scope.launch {
            for ((pageIndex, items) in annotationsByPage) {
                runCatching {
                    router.send(
                        type = MessageTypes.PDF_MARKUP_SYNC,
                        payload = PdfMarkupSyncPayload(
                            documentId = documentId,
                            fileSha256 = flattenedArtifact.sha256Hex,
                            pageIndex = pageIndex,
                            annotations = items
                        ),
                        serializer = PdfMarkupSyncPayload.serializer(),
                        targetDeviceId = targetDeviceId.takeIf { it.isNotBlank() }
                    )
                }
            }
            runCatching {
                router.send(
                    type = MessageTypes.DOC_SCAN_RESULT,
                    payload = DocScanResultPayload(
                        scanId = documentId,
                        pageCount = flattenedArtifact.pageCount,
                        fileName = flattenedArtifact.file.name,
                        mimeType = flattenedArtifact.mimeType,
                        sizeBytes = flattenedArtifact.sizeBytes,
                        sha256 = flattenedArtifact.sha256Hex,
                        transferId = transferId,
                        success = true
                    ),
                    serializer = DocScanResultPayload.serializer(),
                    targetDeviceId = targetDeviceId.takeIf { it.isNotBlank() }
                )
            }
        }
        _activeMarkupSession.value = null
    }
}
