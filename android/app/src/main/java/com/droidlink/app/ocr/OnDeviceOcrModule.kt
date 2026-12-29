// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.ocr

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import androidx.annotation.Keep
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.OcrRequestPayload
import com.droidlink.app.protocol.OcrResultPayload
import com.droidlink.app.protocol.OcrTextBlockItem
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.util.Locale
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

@Keep
@Serializable
data class OcrExtractedEntities(
    val urls: List<String> = emptyList(),
    val upiIds: List<String> = emptyList(),
    val trackingNumbers: List<String> = emptyList(),
    val qrPayloads: List<String> = emptyList()
)

/**
 * `[FEAT-10]` Pure, deterministic on-device entity extractor for OCR text & QR payloads:
 * extracts URLs, UPI VPAs, shipment tracking numbers (UPS, UPU S10/India Post, USPS/FedEx/DHL),
 * and structured QR payloads with zero network or cloud dependencies.
 */
object OcrEntityParser {

    private val URL_REGEX = Regex(
        """(?i)\b(?:https?://[^\s<>'"()\[\]{}]+|www\.[a-z0-9.-]+\.[a-z]{2,}(?:/[^\s<>'"()\[\]{}]*)?)"""
    )

    // UPI VPAs take the form `handle@psp` where PSP contains letters/digits only (never a dot TLD like `.com`).
    private val UPI_REGEX = Regex(
        """(?i)(?<![A-Za-z0-9._%+-])([A-Za-z0-9][A-Za-z0-9._-]{1,63}@[A-Za-z][A-Za-z0-9]{1,31})(?![A-Za-z0-9.])"""
    )

    private val UPS_TRACKING_REGEX = Regex("""\b1Z[A-Z0-9]{16}\b""")
    private val UPU_S10_TRACKING_REGEX = Regex("""\b[A-Z]{2}\d{9}[A-Z]{2}\b""")
    private val USPS_20_TO_22_REGEX = Regex("""\b(?:94|93|92|95)\d{18,20}\b""")
    private val LABELED_TRACKING_REGEX = Regex(
        """(?i)\b(?:tracking(?:\s*(?:number|no\.?|id|#))?|awb(?:\s*(?:no\.?|#))?|waybill(?:\s*(?:no\.?|#))?)\s*[:#-]?\s*([A-Z0-9-]{8,26})\b"""
    )
    private val QR_PAYLOAD_REGEX = Regex(
        """(?i)\b(?:upi://pay\?[^\s]+|WIFI:[^\s]+|dl2://[^\s]+|droidlink://[^\s]+)"""
    )

    private val NON_UPI_HANDLES = setOf(
        "localhost", "example", "test", "invalid"
    )

    fun extract(text: String, detectedQrPayloads: List<String> = emptyList()): OcrExtractedEntities {
        val urls = linkedSetOf<String>()
        val upiIds = linkedSetOf<String>()
        val tracking = linkedSetOf<String>()
        val qrPayloads = linkedSetOf<String>()

        detectedQrPayloads
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .forEach { payload ->
                qrPayloads.add(payload)
                if (payload.startsWith("http://", ignoreCase = true) ||
                    payload.startsWith("https://", ignoreCase = true)
                ) {
                    urls.add(cleanTrailingPunctuation(payload))
                }
                extractUpiFromUpiUri(payload)?.let { upiIds.add(it) }
            }

        QR_PAYLOAD_REGEX.findAll(text).forEach { match ->
            val raw = cleanTrailingPunctuation(match.value)
            qrPayloads.add(raw)
            extractUpiFromUpiUri(raw)?.let { upiIds.add(it) }
        }

        URL_REGEX.findAll(text).forEach { match ->
            val cleaned = cleanTrailingPunctuation(match.value)
            val normalized = if (cleaned.startsWith("www.", ignoreCase = true)) {
                "https://$cleaned"
            } else {
                cleaned
            }
            urls.add(normalized)
        }

        UPI_REGEX.findAll(text).forEach { match ->
            val candidate = match.groupValues[1]
            val psp = candidate.substringAfter('@').lowercase(Locale.ROOT)
            if (psp !in NON_UPI_HANDLES && !isInsideUrl(text, match.range)) {
                upiIds.add(candidate.lowercase(Locale.ROOT))
            }
        }

        UPS_TRACKING_REGEX.findAll(text).forEach { tracking.add(it.value) }
        UPU_S10_TRACKING_REGEX.findAll(text).forEach { tracking.add(it.value) }
        USPS_20_TO_22_REGEX.findAll(text).forEach { tracking.add(it.value) }
        LABELED_TRACKING_REGEX.findAll(text).forEach { match ->
            val code = match.groupValues[1].trim('-')
            if (code.any { it.isDigit() } && code.length >= 8) {
                tracking.add(code.uppercase(Locale.ROOT))
            }
        }

        return OcrExtractedEntities(
            urls = urls.toList(),
            upiIds = upiIds.toList(),
            trackingNumbers = tracking.toList(),
            qrPayloads = qrPayloads.toList()
        )
    }

    private fun extractUpiFromUpiUri(uri: String): String? {
        if (!uri.startsWith("upi://", ignoreCase = true)) return null
        val query = uri.substringAfter('?', "")
        for (pair in query.split('&')) {
            val key = pair.substringBefore('=').lowercase(Locale.ROOT)
            if (key == "pa") {
                val value = pair.substringAfter('=', "").trim()
                if (value.contains('@') && !value.substringAfter('@').contains('.')) {
                    return value.lowercase(Locale.ROOT)
                }
            }
        }
        return null
    }

    private fun cleanTrailingPunctuation(raw: String): String =
        raw.trimEnd('.', ',', ';', ':', '!', '?', ')', ']', '}')

    private fun isInsideUrl(fullText: String, range: IntRange): Boolean {
        val windowStart = (range.first - 16).coerceAtLeast(0)
        val prefix = fullText.substring(windowStart, range.first)
        return prefix.contains("://") && !prefix.substringAfterLast("://").contains(' ')
    }
}

/**
 * `[FEAT-10]` 100% On-Device OCR ("Live Text") backed by Google ML Kit Text Recognition
 * (bundled local model — zero cloud API calls, zero telemetry).
 */
class OnDeviceOcrModule(
    context: Context,
    private val router: DroidLinkTransportRouter
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext

    override val handledTypes: Set<String> = setOf(
        MessageTypes.OCR_REQUEST
    )

    private val _latestResult = MutableStateFlow<OcrResultPayload?>(null)
    val latestResult: StateFlow<OcrResultPayload?> = _latestResult.asStateFlow()

    private val _latestEntities = MutableStateFlow(OcrExtractedEntities())
    val latestEntities: StateFlow<OcrExtractedEntities> = _latestEntities.asStateFlow()

    private val recognizer by lazy {
        TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        if (envelope.type != MessageTypes.OCR_REQUEST) return
        val req = ProtocolCodec.decodePayload(envelope, OcrRequestPayload.serializer())
        val result = processRequest(req)
        _latestResult.value = result
        _latestEntities.value = OcrEntityParser.extract(result.fullText)
        router.send(
            type = MessageTypes.OCR_RESULT,
            payload = result,
            serializer = OcrResultPayload.serializer(),
            targetDeviceId = envelope.deviceId
        )
    }

    suspend fun processRequest(request: OcrRequestPayload): OcrResultPayload = withContext(Dispatchers.Default) {
        val startedMs = System.currentTimeMillis()
        val b64 = request.imageBase64?.takeIf { it.isNotBlank() }
            ?: return@withContext OcrResultPayload(
                requestId = request.requestId,
                fullText = "",
                engine = ENGINE_MLKIT,
                latencyMs = System.currentTimeMillis() - startedMs,
                errorMessage = "Missing imageBase64 payload for on-device OCR"
            )

        val bytes = runCatching { Base64.decode(b64, Base64.DEFAULT) }.getOrNull()
            ?: return@withContext OcrResultPayload(
                requestId = request.requestId,
                fullText = "",
                engine = ENGINE_MLKIT,
                latencyMs = System.currentTimeMillis() - startedMs,
                errorMessage = "Invalid base64 image payload"
            )

        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            ?: return@withContext OcrResultPayload(
                requestId = request.requestId,
                fullText = "",
                engine = ENGINE_MLKIT,
                latencyMs = System.currentTimeMillis() - startedMs,
                errorMessage = "Unable to decode image bitmap"
            )

        try {
            recognizeBitmap(bitmap = bitmap, requestId = request.requestId, startedMs = startedMs)
        } finally {
            bitmap.recycle()
        }
    }

    suspend fun recognizeBitmap(
        bitmap: Bitmap,
        requestId: String = java.util.UUID.randomUUID().toString(),
        startedMs: Long = System.currentTimeMillis()
    ): OcrResultPayload = withContext(Dispatchers.Default) {
        runCatching {
            val inputImage = InputImage.fromBitmap(bitmap, 0)
            val visionText = awaitTextRecognition(inputImage)
            val imgW = bitmap.width.coerceAtLeast(1).toDouble()
            val imgH = bitmap.height.coerceAtLeast(1).toDouble()

            val blocks = visionText.textBlocks.map { block ->
                val box = block.boundingBox
                val normX = ((box?.left ?: 0) / imgW).coerceIn(0.0, 1.0)
                val normY = ((box?.top ?: 0) / imgH).coerceIn(0.0, 1.0)
                val normW = ((box?.width() ?: 0) / imgW).coerceIn(0.0, 1.0)
                val normH = ((box?.height() ?: 0) / imgH).coerceIn(0.0, 1.0)
                OcrTextBlockItem(
                    text = block.text,
                    confidence = 0.95,
                    normX = normX,
                    normY = normY,
                    normWidth = normW,
                    normHeight = normH
                )
            }

            val result = OcrResultPayload(
                requestId = requestId,
                fullText = visionText.text,
                blocks = blocks,
                detectedLanguage = visionText.textBlocks.firstOrNull()?.recognizedLanguage,
                engine = ENGINE_MLKIT,
                latencyMs = (System.currentTimeMillis() - startedMs).coerceAtLeast(0L)
            )
            _latestResult.value = result
            _latestEntities.value = OcrEntityParser.extract(result.fullText)
            result
        }.getOrElse { err ->
            OcrResultPayload(
                requestId = requestId,
                fullText = "",
                engine = ENGINE_MLKIT,
                latencyMs = (System.currentTimeMillis() - startedMs).coerceAtLeast(0L),
                errorMessage = err.message ?: "On-device ML Kit text recognition failed"
            )
        }
    }

    fun copyExtractedTextToClipboard(text: String) {
        if (text.isBlank()) return
        val cm = appContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        cm.setPrimaryClip(ClipData.newPlainText("DroidLink Live Text", text))
    }

    private suspend fun awaitTextRecognition(image: InputImage): Text =
        suspendCancellableCoroutine { cont ->
            recognizer.process(image)
                .addOnSuccessListener { result ->
                    if (cont.isActive) cont.resume(result)
                }
                .addOnFailureListener { ex ->
                    if (cont.isActive) cont.resumeWithException(ex)
                }
        }

    companion object {
        const val ENGINE_MLKIT = "mlkit"
    }
}
