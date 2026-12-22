package com.macconnect.app.transfer

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Base64
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import com.macconnect.app.protocol.*
import com.macconnect.app.security.IdentityStore
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.io.RandomAccessFile
import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.UUID
import java.util.concurrent.Callable
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

data class OutboundStreamSource(
    val name: String,
    val size: Long,
    val mimeType: String,
    val relativePath: String? = null,
    val openStream: () -> InputStream?
)

data class TransferJob(
    val sessionId: String,
    val isOutbound: Boolean,
    val peerName: String,
    val fileNames: List<String>,
    val mimeTypes: List<String> = emptyList(),
    val previewBase64List: List<String> = emptyList(),
    val containsFolders: Boolean = false,
    val totalBytes: Long,
    val transferredBytes: Long,
    val bytesPerSecond: Long = 0L,
    val etaSeconds: Long? = null,
    val state: State,
    val errorReason: String? = null,
    val savedPaths: List<String> = emptyList(),
    val retrySources: List<OutboundStreamSource> = emptyList()
) {
    enum class State { AWAITING_ACCEPTANCE, WAITING, TRANSFERRING, COMPLETED, CANCELLED, FAILED }

    val progressFraction: Float
        get() = if (totalBytes > 0L) (transferredBytes.toDouble() / totalBytes.toDouble()).toFloat().coerceIn(0f, 1f) else 0f

    val canRetry: Boolean
        get() = isOutbound && retrySources.isNotEmpty() && (state == State.FAILED || state == State.CANCELLED)

    val summaryTitle: String
        get() = when {
            fileNames.size == 1 -> fileNames.first()
            containsFolders -> "${fileNames.size} items (folder)"
            else -> "${fileNames.size} items"
        }
}

/**
 * Multi-threaded TLS 1.3 chunked file & folder transfer engine supporting 4 parallel stream lanes,
 * AirDrop Accept/Decline approval, photo thumbnail previews, SAF folder tree traversal,
 * deterministic `.part` byte-offset resume (`BinaryStatus.RESUME_OFFSET`), subfolder preservation
 * inside `Downloads/DroidLink`, SHA-256 verification, and automatic retry on transient drops.
 */
class TransferCoordinator(
    private val identityStore: IdentityStore,
    private val saveDirectoryProvider: () -> File,
    private val onFileSavedCallback: ((File) -> Unit)? = null,
    private val preferredPort: Int = WireProtocol.DEFAULT_TRANSFER_PORT
) {
    var onListening: ((Int) -> Unit)? = null
    var onJobUpdated: ((TransferJob) -> Unit)? = null
    var sendOffer: ((TransferOfferPayload) -> Unit)? = null
    var sendDecision: ((TransferDecisionPayload) -> Unit)? = null
    var sendCancel: ((TransferCancelPayload) -> Unit)? = null
    var sendComplete: ((TransferCompletePayload) -> Unit)? = null
    var fallbackHostsProvider: (() -> List<String>)? = null

    private val timeoutScheduler = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "mc-xfer-watchdog").apply { isDaemon = true }
    }

    private class SpeedTracker(private val totalBytes: Long) {
        private var startMs = System.currentTimeMillis()
        private var lastSampleMs = startMs
        private var lastBytes = 0L
        @Volatile var emaSpeedBps: Double = 0.0

        @Synchronized
        fun sample(currentBytes: Long): Pair<Long, Long?> {
            val now = System.currentTimeMillis()
            val dtMs = (now - lastSampleMs).coerceAtLeast(1L)
            if (dtMs >= 100L) {
                val delta = (currentBytes - lastBytes).coerceAtLeast(0L)
                val inst = (delta * 1000.0) / dtMs.toDouble()
                emaSpeedBps = if (emaSpeedBps <= 1.0) inst else (0.35 * inst + 0.65 * emaSpeedBps)
                lastSampleMs = now
                lastBytes = currentBytes
            }
            val speed = emaSpeedBps.toLong().coerceAtLeast(0L)
            val remaining = (totalBytes - currentBytes).coerceAtLeast(0L)
            val eta = if (speed > 1024L && remaining > 0L) (remaining / speed).coerceAtLeast(1L) else if (remaining == 0L) 0L else null
            return speed to eta
        }
    }

    private class OutboundSession(
        val offer: TransferOfferPayload,
        val sourcesById: Map<String, OutboundStreamSource>,
        val peerHost: String,
        @Volatile var job: TransferJob
    ) {
        val bytesSent = AtomicLong(0L)
        val tracker = SpeedTracker(offer.totalBytes)
        val activeSockets = ConcurrentHashMap.newKeySet<SSLSocket>()
        @Volatile var cancelled = false

        fun cancel() {
            cancelled = true
            for (s in activeSockets) {
                try { s.close() } catch (_: Exception) {}
            }
            activeSockets.clear()
        }
    }

    private class InboundSession(
        val offer: TransferOfferPayload,
        val saveDir: File,
        @Volatile var accepted: Boolean,
        @Volatile var job: TransferJob
    ) {
        val bytesReceived = AtomicLong(0L)
        val tracker = SpeedTracker(offer.totalBytes)
        val completedPaths = ConcurrentHashMap<String, String>()
    }

    private val acceptorPool = Executors.newCachedThreadPool { r ->
        Thread(r, "mc-xfer-io").apply { isDaemon = true }
    }
    private val lanePool = Executors.newFixedThreadPool(WireProtocol.PARALLEL_TRANSFER_STREAMS) { r ->
        Thread(r, "mc-xfer-lane").apply { isDaemon = true }
    }

    private val outboundSessions = ConcurrentHashMap<String, OutboundSession>()
    private val inboundSessions = ConcurrentHashMap<String, InboundSession>()
    @Volatile private var serverSocket: SSLServerSocket? = null
    @Volatile var boundPort: Int = preferredPort
        private set

    fun startServer() {
        if (serverSocket != null) return
        val (sslCtx, _) = identityStore.createSslContext(requireAlreadyTrusted = true)
        val srv = try {
            sslCtx.serverSocketFactory.createServerSocket() as SSLServerSocket
        } catch (_: Exception) {
            return
        }
        IdentityStore.configureTls13(srv)
        srv.reuseAddress = true
        srv.needClientAuth = true
        try {
            srv.bind(InetSocketAddress("0.0.0.0", preferredPort))
        } catch (_: Exception) {
            srv.bind(InetSocketAddress("0.0.0.0", 0))
        }
        boundPort = srv.localPort
        serverSocket = srv
        onListening?.invoke(boundPort)

        acceptorPool.execute {
            while (serverSocket === srv && !srv.isClosed) {
                val client = try {
                    srv.accept() as SSLSocket
                } catch (_: Exception) {
                    break
                }
                acceptorPool.execute { handleInboundSocket(client) }
            }
        }
    }

    fun stop() {
        val srv = serverSocket
        serverSocket = null
        try { srv?.close() } catch (_: Exception) {}
        for (o in outboundSessions.values) o.cancel()
        outboundSessions.clear()
        inboundSessions.clear()
    }

    fun sendAndroidUris(context: Context, uris: List<Uri>, peerName: String, peerHost: String, senderLabel: String) {
        val appCtx = context.applicationContext
        val resolver = appCtx.contentResolver
        val sources = uris.take(WireProtocol.MAX_FILES_PER_OFFER).mapNotNull { uri ->
            var displayName = "shared_file"
            var byteSize = -1L
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (nameIdx >= 0 && !cursor.isNull(nameIdx)) displayName = cursor.getString(nameIdx)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) byteSize = cursor.getLong(sizeIdx)
                }
            }
            if (byteSize < 0L) {
                byteSize = resolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1L
            }
            if (byteSize < 0L) return@mapNotNull null
            val mime = resolver.getType(uri) ?: guessMime(displayName)
            OutboundStreamSource(
                name = InputGuard.sanitizeFileName(displayName),
                size = byteSize,
                mimeType = mime,
                relativePath = null,
                openStream = { resolver.openInputStream(uri) }
            )
        }
        if (sources.isNotEmpty()) {
            startOutboundSources(sources, peerName, peerHost, senderLabel)
        }
    }

    /**
     * Streams an entire Android SAF directory tree (`ActivityResultContracts.OpenDocumentTree`) recursively to Mac,
     * preserving subfolder hierarchy inside `~/Downloads/` via `relativePath`.
     */
    fun sendAndroidFolderTree(context: Context, treeUri: Uri, peerName: String, peerHost: String, senderLabel: String) {
        val appCtx = context.applicationContext
        acceptorPool.execute {
            val resolver = appCtx.contentResolver
            val rootDocId = try { DocumentsContract.getTreeDocumentId(treeUri) } catch (_: Exception) { null } ?: return@execute
            val rootDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootDocId)
            var rootName = "SharedFolder"
            try {
                resolver.query(rootDocUri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst() && !c.isNull(0)) rootName = InputGuard.sanitizeFileName(c.getString(0))
                }
            } catch (_: Exception) {
            }

            val sources = mutableListOf<OutboundStreamSource>()

            fun walk(docId: String, currentRelPath: String, depth: Int) {
                if (depth > 7 || sources.size >= WireProtocol.MAX_FILES_PER_OFFER) return
                val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
                val projection = arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_SIZE
                )
                val childDirs = mutableListOf<Pair<String, String>>()
                try {
                    resolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                        while (cursor.moveToNext() && sources.size < WireProtocol.MAX_FILES_PER_OFFER) {
                            val childId = cursor.getString(0) ?: continue
                            val rawName = cursor.getString(1) ?: "file"
                            val cleanName = InputGuard.sanitizeFileName(rawName)
                            val mime = cursor.getString(2) ?: "application/octet-stream"
                            val size = if (!cursor.isNull(3)) cursor.getLong(3) else -1L

                            if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                                childDirs.add(childId to "$currentRelPath/$cleanName")
                            } else {
                                val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, childId)
                                val resolvedSize = if (size >= 0L) size else (resolver.openAssetFileDescriptor(docUri, "r")?.use { it.length } ?: -1L)
                                if (resolvedSize >= 0L) {
                                    sources.add(
                                        OutboundStreamSource(
                                            name = cleanName,
                                            size = resolvedSize,
                                            mimeType = mime,
                                            relativePath = InputGuard.sanitizeRelativeFolder(currentRelPath),
                                            openStream = { resolver.openInputStream(docUri) }
                                        )
                                    )
                                }
                            }
                        }
                    }
                } catch (_: Exception) {
                }
                for ((subId, subRel) in childDirs) {
                    walk(subId, subRel, depth + 1)
                }
            }

            walk(rootDocId, rootName, 0)
            if (sources.isNotEmpty()) {
                startOutboundSources(sources, peerName, peerHost, senderLabel)
            }
        }
    }

    fun sendFilesOrFolders(entries: List<File>, peerName: String, peerHost: String, senderLabel: String) {
        val sources = mutableListOf<OutboundStreamSource>()
        for (entry in entries) {
            if (!entry.exists() || !entry.canRead()) continue
            if (entry.isFile) {
                sources.add(
                    OutboundStreamSource(
                        name = InputGuard.sanitizeFileName(entry.name),
                        size = entry.length(),
                        mimeType = guessMime(entry.name),
                        relativePath = null,
                        openStream = { FileInputStream(entry) }
                    )
                )
            } else if (entry.isDirectory) {
                val rootParent = entry.parentFile ?: entry
                entry.walkTopDown().filter { it.isFile && it.canRead() }.take(WireProtocol.MAX_FILES_PER_OFFER).forEach { child ->
                    val relFolder = child.parentFile?.relativeToOrNull(rootParent)?.path
                    sources.add(
                        OutboundStreamSource(
                            name = InputGuard.sanitizeFileName(child.name),
                            size = child.length(),
                            mimeType = guessMime(child.name),
                            relativePath = InputGuard.sanitizeRelativeFolder(relFolder),
                            openStream = { FileInputStream(child) }
                        )
                    )
                }
            }
        }
        if (sources.isNotEmpty()) {
            startOutboundSources(sources.take(WireProtocol.MAX_FILES_PER_OFFER), peerName, peerHost, senderLabel)
        }
    }

    fun startOutboundSources(sources: List<OutboundStreamSource>, peerName: String, peerHost: String, senderLabel: String) {
        acceptorPool.execute {
            val descriptors = mutableListOf<TransferFileDescriptor>()
            val sourceMap = mutableMapOf<String, OutboundStreamSource>()
            val previews = mutableListOf<String>()
            var hasFolders = false
            var totalBytes = 0L

            for (src in sources) {
                val hash = computeSha256(src.openStream) ?: continue
                val fileId = UUID.randomUUID().toString()
                val rel = InputGuard.sanitizeRelativeFolder(src.relativePath)
                if (rel != null) hasFolders = true

                var thumbB64: String? = null
                if (previews.size < 3 && src.mimeType.startsWith("image/") && src.size in 1..(20L * 1024L * 1024L)) {
                    thumbB64 = makeThumbnailBase64(src.openStream)
                    if (thumbB64 != null) previews.add(thumbB64)
                }

                descriptors.add(
                    TransferFileDescriptor(
                        fileId = fileId,
                        name = InputGuard.sanitizeFileName(src.name),
                        size = src.size,
                        mimeType = src.mimeType,
                        sha256 = hash,
                        relativePath = rel,
                        previewBase64 = thumbB64
                    )
                )
                sourceMap[fileId] = src
                totalBytes += src.size
            }
            if (descriptors.isEmpty()) return@execute

            val sessionId = UUID.randomUUID().toString()
            val secret = randomAlphaNum(32)
            val offer = TransferOfferPayload(
                sessionId = sessionId,
                sessionSecret = secret,
                senderName = senderLabel,
                files = descriptors,
                totalBytes = totalBytes,
                transferPort = boundPort
            )
            val job = TransferJob(
                sessionId = sessionId,
                isOutbound = true,
                peerName = peerName,
                fileNames = descriptors.map { it.name },
                mimeTypes = descriptors.map { it.mimeType },
                previewBase64List = previews,
                containsFolders = hasFolders,
                totalBytes = totalBytes,
                transferredBytes = 0L,
                state = TransferJob.State.WAITING,
                retrySources = sources
            )
            outboundSessions[sessionId] = OutboundSession(offer, sourceMap, peerHost, job)
            onJobUpdated?.invoke(job)
            sendOffer?.invoke(offer)

            // Guard against hanging forever in WAITING ("Sending...") if offer is dropped or peer offline
            timeoutScheduler.schedule({
                val pending = outboundSessions[sessionId]
                if (pending != null && pending.job.state == TransferJob.State.WAITING && !pending.cancelled) {
                    failOutbound(
                        sessionId,
                        "Timed out waiting for Mac to accept transfer (15s). Verify Wi-Fi LAN connection and retry."
                    )
                }
            }, 15L, java.util.concurrent.TimeUnit.SECONDS)
        }
    }

    fun handlePeerDecision(decision: TransferDecisionPayload) {
        val session = outboundSessions[decision.sessionId] ?: return
        if (!decision.accepted) {
            outboundSessions.remove(decision.sessionId)
            session.job = session.job.copy(
                state = TransferJob.State.FAILED,
                errorReason = decision.reason ?: "Declined on Mac"
            )
            onJobUpdated?.invoke(session.job)
            return
        }
        session.job = session.job.copy(state = TransferJob.State.TRANSFERRING)
        onJobUpdated?.invoke(session.job)

        acceptorPool.execute {
            streamOutboundParallel(session, session.peerHost, decision.transferPort)
        }
    }

    private fun resolveOutboundEndpoints(primaryHost: String, decisionPort: Int): List<Pair<String, Int>> {
        val ordered = LinkedHashSet<Pair<String, Int>>()
        if (InputGuard.isLoopbackOrLocalPeerIpv4(primaryHost) && InputGuard.isValidPort(decisionPort)) {
            ordered.add(primaryHost to decisionPort)
        }
        val lanPort = if (decisionPort == WireProtocol.USB_FORWARDED_TRANSFER_PORT) {
            WireProtocol.DEFAULT_TRANSFER_PORT
        } else {
            decisionPort
        }
        if (primaryHost == "127.0.0.1") {
            fallbackHostsProvider?.invoke().orEmpty()
                .filter { it.isNotBlank() && it != "127.0.0.1" && InputGuard.isLoopbackOrLocalPeerIpv4(it) }
                .forEach { lanIp ->
                    if (InputGuard.isValidPort(lanPort)) ordered.add(lanIp to lanPort)
                    ordered.add(lanIp to WireProtocol.DEFAULT_TRANSFER_PORT)
                }
        } else {
            fallbackHostsProvider?.invoke().orEmpty()
                .filter { it.isNotBlank() && it != primaryHost && it != "127.0.0.1" && InputGuard.isLoopbackOrLocalPeerIpv4(it) }
                .forEach { lanIp ->
                    if (InputGuard.isValidPort(lanPort)) ordered.add(lanIp to lanPort)
                }
        }
        return ordered.toList()
    }

    private fun streamOutboundParallel(session: OutboundSession, host: String, port: Int) {
        val candidates = resolveOutboundEndpoints(host, port)
        if (candidates.isEmpty()) {
            failOutbound(session.offer.sessionId, "No valid local Wi-Fi transfer target for $host:$port")
            return
        }
        val (sslCtx, _) = identityStore.createSslContext(requireAlreadyTrusted = true)
        val lastError = java.util.concurrent.atomic.AtomicReference<String?>(null)

        val tasks = session.offer.files.map { desc ->
            Callable<Boolean> {
                if (session.cancelled) return@Callable false
                val src = session.sourcesById[desc.fileId] ?: return@Callable false
                for ((candidateHost, candidatePort) in candidates) {
                    var attempt = 0
                    val maxAttempts = if (candidateHost == "127.0.0.1") 1 else 2
                    while (attempt < maxAttempts && !session.cancelled) {
                        attempt++
                        val ok = sendSingleFileWithResume(sslCtx, candidateHost, candidatePort, session, desc, src, lastError)
                        if (ok) return@Callable true
                        if (attempt < maxAttempts && !session.cancelled) {
                            try { Thread.sleep(250L * attempt) } catch (_: InterruptedException) { break }
                        }
                    }
                }
                false
            }
        }

        val allSucceeded = try {
            lanePool.invokeAll(tasks).all { future ->
                try { future.get() } catch (_: Exception) { false }
            }
        } catch (_: Exception) {
            false
        }

        if (!allSucceeded) {
            if (!session.cancelled) {
                val detail = lastError.get() ?: "Transfer timed out or failed SHA-256 verification"
                failOutbound(session.offer.sessionId, detail)
            }
            return
        }

        val done = outboundSessions.remove(session.offer.sessionId) ?: return
        done.job = done.job.copy(
            transferredBytes = done.job.totalBytes,
            etaSeconds = 0L,
            state = TransferJob.State.COMPLETED
        )
        onJobUpdated?.invoke(done.job)
        sendComplete?.invoke(TransferCompletePayload(session.offer.sessionId, session.offer.files.size))
    }

    private fun sendSingleFileWithResume(
        sslCtx: javax.net.ssl.SSLContext,
        host: String,
        port: Int,
        session: OutboundSession,
        desc: TransferFileDescriptor,
        src: OutboundStreamSource,
        lastError: java.util.concurrent.atomic.AtomicReference<String?>
    ): Boolean {
        val socket = (sslCtx.socketFactory.createSocket() as? SSLSocket) ?: return false
        session.activeSockets.add(socket)
        var accountedInThisAttempt = 0L
        val connectTimeoutMs = if (host == "127.0.0.1") 2_500 else 10_000
        return try {
            IdentityStore.configureTls13(socket)
            socket.soTimeout = 10_000
            socket.tcpNoDelay = true
            socket.sendBufferSize = 1024 * 1024
            socket.connect(InetSocketAddress(host, port), connectTimeoutMs)
            socket.startHandshake()

            val out = DataOutputStream(BufferedOutputStream(socket.outputStream, WireProtocol.FILE_CHUNK_SIZE))
            val inp = DataInputStream(BufferedInputStream(socket.inputStream))

            val header = BinaryStreamHeader(
                sessionId = session.offer.sessionId,
                sessionSecret = session.offer.sessionSecret,
                fileId = desc.fileId,
                name = desc.name,
                size = desc.size,
                sha256 = desc.sha256,
                offset = 0L,
                relativePath = desc.relativePath
            )
            val headerBytes = WireProtocol.gson.toJson(header).toByteArray(StandardCharsets.UTF_8)
            out.writeInt(headerBytes.size)
            out.write(headerBytes)
            out.flush()

            val status = inp.readUnsignedByte()
            val resumeOffset = when (status) {
                WireProtocol.BinaryStatus.READY -> 0L
                WireProtocol.BinaryStatus.RESUME_OFFSET -> inp.readLong().coerceIn(0L, desc.size)
                else -> return false
            }

            if (resumeOffset > 0L) {
                accountedInThisAttempt += resumeOffset
                val cur = session.bytesSent.addAndGet(resumeOffset).coerceAtMost(session.offer.totalBytes)
                val (spd, eta) = session.tracker.sample(cur)
                session.job = session.job.copy(transferredBytes = cur, bytesPerSecond = spd, etaSeconds = eta)
                onJobUpdated?.invoke(session.job)
            }

            val fileIn = src.openStream() ?: return false
            fileIn.use { reader ->
                skipExact(reader, resumeOffset)
                val buf = ByteArray(WireProtocol.FILE_CHUNK_SIZE)
                var remaining = desc.size - resumeOffset
                var lastEmit = 0L
                var unemitted = 0L
                while (remaining > 0L) {
                    if (session.cancelled) return false
                    val ask = minOf(buf.size.toLong(), remaining).toInt()
                    val n = reader.read(buf, 0, ask)
                    if (n <= 0) return false
                    out.write(buf, 0, n)
                    remaining -= n
                    unemitted += n
                    accountedInThisAttempt += n
                    val now = System.currentTimeMillis()
                    if (now - lastEmit >= 120L || remaining == 0L) {
                        lastEmit = now
                        val totalNow = session.bytesSent.addAndGet(unemitted).coerceAtMost(session.offer.totalBytes)
                        unemitted = 0L
                        val (spd, eta) = session.tracker.sample(totalNow)
                        session.job = session.job.copy(
                            transferredBytes = totalNow,
                            bytesPerSecond = spd,
                            etaSeconds = eta
                        )
                        onJobUpdated?.invoke(session.job)
                    }
                }
                out.flush()
            }

            val verified = inp.readUnsignedByte() == WireProtocol.BinaryStatus.VERIFIED_OK
            if (!verified) {
                lastError.compareAndSet(null, "SHA-256 verification failed for ${desc.name}")
            }
            verified
        } catch (ex: Exception) {
            lastError.compareAndSet(
                null,
                "Transfer error on $host:$port: ${ex.message ?: "timed out (10s)"}"
            )
            if (accountedInThisAttempt > 0L) {
                session.bytesSent.addAndGet(-accountedInThisAttempt)
            }
            false
        } finally {
            session.activeSockets.remove(socket)
            try { socket.close() } catch (_: Exception) {}
        }
    }

    private fun failOutbound(sessionId: String, reason: String) {
        val s = outboundSessions.remove(sessionId) ?: return
        s.job = s.job.copy(state = TransferJob.State.FAILED, errorReason = reason, bytesPerSecond = 0L, etaSeconds = null)
        onJobUpdated?.invoke(s.job)
    }

    fun handleInboundOffer(offer: TransferOfferPayload, autoAcceptTrusted: Boolean = true) {
        if (offer.files.isEmpty() || offer.files.size > WireProtocol.MAX_FILES_PER_OFFER) {
            sendDecision?.invoke(TransferDecisionPayload(offer.sessionId, false, "Invalid file count", boundPort))
            return
        }
        val saveDir = saveDirectoryProvider().apply { mkdirs() }
        if (saveDir.usableSpace in 1 until (offer.totalBytes + 25_000_000L)) {
            sendDecision?.invoke(TransferDecisionPayload(offer.sessionId, false, "Insufficient free space on Android", boundPort))
            return
        }
        val previews = offer.files.mapNotNull { it.previewBase64 }.filter { it.length <= 48_000 }.take(4)
        val hasFolders = offer.files.any { !it.relativePath.isNullOrBlank() }

        val job = TransferJob(
            sessionId = offer.sessionId,
            isOutbound = false,
            peerName = InputGuard.sanitizeLabel(offer.senderName, "Mac"),
            fileNames = offer.files.map { InputGuard.sanitizeFileName(it.name) },
            mimeTypes = offer.files.map { it.mimeType },
            previewBase64List = previews,
            containsFolders = hasFolders,
            totalBytes = offer.totalBytes,
            transferredBytes = 0L,
            state = if (autoAcceptTrusted) TransferJob.State.TRANSFERRING else TransferJob.State.AWAITING_ACCEPTANCE
        )
        inboundSessions[offer.sessionId] = InboundSession(offer, saveDir, autoAcceptTrusted, job)
        onJobUpdated?.invoke(job)
        if (autoAcceptTrusted) {
            sendDecision?.invoke(TransferDecisionPayload(offer.sessionId, true, null, boundPort))
        }
    }

    fun acceptInboundSession(sessionId: String) {
        val s = inboundSessions[sessionId] ?: return
        if (s.accepted) return
        s.accepted = true
        s.job = s.job.copy(state = TransferJob.State.TRANSFERRING)
        onJobUpdated?.invoke(s.job)
        sendDecision?.invoke(TransferDecisionPayload(sessionId, true, null, boundPort))
    }

    fun declineInboundSession(sessionId: String) {
        val s = inboundSessions.remove(sessionId) ?: return
        s.job = s.job.copy(state = TransferJob.State.CANCELLED, bytesPerSecond = 0L, etaSeconds = null)
        onJobUpdated?.invoke(s.job)
        sendDecision?.invoke(TransferDecisionPayload(sessionId, false, "Declined on Android", boundPort))
    }

    fun cancelSession(sessionId: String) {
        outboundSessions.remove(sessionId)?.let { s ->
            s.cancel()
            s.job = s.job.copy(state = TransferJob.State.CANCELLED, bytesPerSecond = 0L, etaSeconds = null)
            onJobUpdated?.invoke(s.job)
            sendCancel?.invoke(TransferCancelPayload(sessionId, "Cancelled on Android"))
        }
        inboundSessions.remove(sessionId)?.let { s ->
            val wasWaiting = !s.accepted
            s.job = s.job.copy(state = TransferJob.State.CANCELLED, bytesPerSecond = 0L, etaSeconds = null)
            onJobUpdated?.invoke(s.job)
            if (wasWaiting) {
                sendDecision?.invoke(TransferDecisionPayload(sessionId, false, "Declined on Android", boundPort))
            } else {
                sendCancel?.invoke(TransferCancelPayload(sessionId, "Cancelled on Android"))
            }
        }
    }

    fun handleRemoteCancel(cancel: TransferCancelPayload) {
        outboundSessions.remove(cancel.sessionId)?.let { s ->
            s.cancel()
            s.job = s.job.copy(state = TransferJob.State.CANCELLED, bytesPerSecond = 0L, etaSeconds = null)
            onJobUpdated?.invoke(s.job)
        }
        inboundSessions.remove(cancel.sessionId)?.let { s ->
            s.job = s.job.copy(state = TransferJob.State.CANCELLED, bytesPerSecond = 0L, etaSeconds = null)
            onJobUpdated?.invoke(s.job)
        }
    }

    private fun handleInboundSocket(socket: SSLSocket) {
        try {
            IdentityStore.configureTls13(socket)
            socket.soTimeout = 40_000
            socket.tcpNoDelay = true
            socket.receiveBufferSize = 1024 * 1024
            socket.startHandshake()
            val peerCerts = socket.session.peerCertificates
            if (peerCerts.isEmpty()) return
            val peerFp = WireProtocol.sha256Hex((peerCerts[0] as X509Certificate).encoded)
            if (identityStore.isTrusted(peerFp) == null) return

            val inp = DataInputStream(BufferedInputStream(socket.inputStream, WireProtocol.FILE_CHUNK_SIZE))
            val out = DataOutputStream(BufferedOutputStream(socket.outputStream))

            val headerLen = inp.readInt()
            if (headerLen !in 1..WireProtocol.MAX_TRANSFER_HEADER_BYTES) {
                out.writeByte(WireProtocol.BinaryStatus.REJECTED)
                out.flush()
                return
            }
            val headerBytes = ByteArray(headerLen)
            inp.readFully(headerBytes)
            val header = WireProtocol.gson.fromJson(String(headerBytes, StandardCharsets.UTF_8), BinaryStreamHeader::class.java)

            val session = inboundSessions[header.sessionId]
            val expected = session?.offer?.files?.firstOrNull { it.fileId == header.fileId }
            if (session == null || !session.accepted || expected == null ||
                session.offer.sessionSecret != header.sessionSecret ||
                expected.size != header.size ||
                !expected.sha256.equals(header.sha256, ignoreCase = true)
            ) {
                out.writeByte(WireProtocol.BinaryStatus.REJECTED)
                out.flush()
                return
            }

            val subFolder = InputGuard.sanitizeRelativeFolder(header.relativePath ?: expected.relativePath)
            val destFolder = if (subFolder != null) File(session.saveDir, subFolder).apply { mkdirs() } else session.saveDir
            if (!destFolder.canonicalPath.startsWith(session.saveDir.canonicalPath)) {
                out.writeByte(WireProtocol.BinaryStatus.REJECTED)
                out.flush()
                return
            }

            val part = File(destFolder, ".macconnect-${expected.sha256.take(32).lowercase()}.part")
            val existingLen = if (part.exists() && part.isFile && part.length() in 1 until expected.size) part.length() else 0L

            val digest = MessageDigest.getInstance("SHA-256")
            if (existingLen > 0L) {
                FileInputStream(part).use { prev ->
                    val buf = ByteArray(WireProtocol.FILE_CHUNK_SIZE)
                    var left = existingLen
                    while (left > 0L) {
                        val n = prev.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
                        if (n <= 0) break
                        digest.update(buf, 0, n)
                        left -= n
                    }
                }
                out.writeByte(WireProtocol.BinaryStatus.RESUME_OFFSET)
                out.writeLong(existingLen)
                out.flush()
                session.bytesReceived.addAndGet(existingLen)
            } else {
                if (part.exists()) part.delete()
                out.writeByte(WireProtocol.BinaryStatus.READY)
                out.flush()
            }

            RandomAccessFile(part, "rw").use { raf ->
                raf.seek(existingLen)
                val buf = ByteArray(WireProtocol.FILE_CHUNK_SIZE)
                var remaining = expected.size - existingLen
                var lastEmit = 0L
                var unemitted = 0L
                while (remaining > 0L) {
                    val ask = minOf(buf.size.toLong(), remaining).toInt()
                    val n = inp.read(buf, 0, ask)
                    if (n <= 0) throw EOFException("Stream interrupted")
                    raf.write(buf, 0, n)
                    digest.update(buf, 0, n)
                    remaining -= n
                    unemitted += n
                    val now = System.currentTimeMillis()
                    if (now - lastEmit >= 120L || remaining == 0L) {
                        lastEmit = now
                        val totalNow = session.bytesReceived.addAndGet(unemitted).coerceAtMost(session.offer.totalBytes)
                        unemitted = 0L
                        val (spd, eta) = session.tracker.sample(totalNow)
                        session.job = session.job.copy(
                            transferredBytes = totalNow,
                            bytesPerSecond = spd,
                            etaSeconds = eta
                        )
                        onJobUpdated?.invoke(session.job)
                    }
                }
                raf.fd.sync()
            }

            val computedSha = digest.digest().joinToString("") { "%02X".format(it) }
            if (!computedSha.equals(expected.sha256, ignoreCase = true)) {
                part.delete()
                out.writeByte(WireProtocol.BinaryStatus.HASH_MISMATCH)
                out.flush()
                return
            }

            val finalFile = synchronized(session) {
                val existingLower = (destFolder.list() ?: emptyArray()).map { it.lowercase() }.toMutableSet()
                val safeName = InputGuard.nonCollidingName(expected.name, existingLower)
                val target = File(destFolder, safeName)
                if (!part.renameTo(target)) {
                    part.copyTo(target, overwrite = false)
                    part.delete()
                }
                session.completedPaths[expected.fileId] = target.absolutePath
                target
            }
            onFileSavedCallback?.invoke(finalFile)

            out.writeByte(WireProtocol.BinaryStatus.VERIFIED_OK)
            out.flush()

            if (session.completedPaths.size == session.offer.files.size) {
                inboundSessions.remove(session.offer.sessionId)
                session.job = session.job.copy(
                    transferredBytes = session.job.totalBytes,
                    etaSeconds = 0L,
                    state = TransferJob.State.COMPLETED,
                    savedPaths = session.completedPaths.values.toList()
                )
                onJobUpdated?.invoke(session.job)
            }
        } catch (_: Exception) {
            // Leave deterministic .part intact on socket drop so immediate retry resumes cleanly!
        } finally {
            try { socket.close() } catch (_: Exception) {}
        }
    }

    companion object {
        fun defaultSaveDir(context: Context): File {
            val publicDownloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            val dir = File(publicDownloads, WireProtocol.DEFAULT_SAVE_SUBFOLDER)
            if (dir.mkdirs() || dir.exists()) return dir
            return File(context.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), WireProtocol.DEFAULT_SAVE_SUBFOLDER).apply { mkdirs() }
        }

        fun indexAndOptionallyOpen(context: Context, file: File, autoOpen: Boolean) {
            val appCtx = context.applicationContext
            try {
                MediaScannerConnection.scanFile(appCtx, arrayOf(file.absolutePath), null, null)
            } catch (_: Exception) {
            }
            if (!autoOpen) return
            openSavedFile(appCtx, file.absolutePath)
        }

        fun openSavedFile(context: Context, filePath: String): Boolean {
            val appCtx = context.applicationContext
            val file = File(filePath)
            if (!file.exists()) return false
            return try {
                val uri = FileProvider.getUriForFile(appCtx, "${appCtx.packageName}.fileprovider", file)
                val mime = guessMime(file.name)
                val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, mime)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                appCtx.startActivity(viewIntent)
                true
            } catch (_: Exception) {
                false
            }
        }

        private fun makeThumbnailBase64(openStream: () -> InputStream?): String? {
            return try {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                openStream()?.use { BitmapFactory.decodeStream(it, null, bounds) }
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
                var sample = 1
                while (bounds.outWidth / sample > 120 || bounds.outHeight / sample > 120) {
                    sample *= 2
                }
                val opts = BitmapFactory.Options().apply { inSampleSize = sample }
                val decoded = openStream()?.use { BitmapFactory.decodeStream(it, null, opts) } ?: return null
                val scaled = Bitmap.createScaledBitmap(decoded, 56, 56, true)
                val out = ByteArrayOutputStream()
                scaled.compress(Bitmap.CompressFormat.JPEG, 65, out)
                if (scaled !== decoded) decoded.recycle()
                scaled.recycle()
                val bytes = out.toByteArray()
                if (bytes.size <= 24_000) Base64.encodeToString(bytes, Base64.NO_WRAP) else null
            } catch (_: Throwable) {
                null
            }
        }

        private fun guessMime(name: String): String {
            val ext = name.substringAfterLast('.', "").lowercase()
            if (ext.isEmpty()) return "application/octet-stream"
            return try {
                MimeTypeMap.getSingleton()?.getMimeTypeFromExtension(ext)
            } catch (_: Throwable) {
                null
            } ?: java.net.URLConnection.guessContentTypeFromName(name) ?: "application/octet-stream"
        }

        private fun skipExact(inp: InputStream, bytes: Long) {
            var remaining = bytes
            val scratch = ByteArray(16 * 1024)
            while (remaining > 0L) {
                val skipped = inp.skip(remaining)
                if (skipped > 0L) {
                    remaining -= skipped
                } else {
                    val n = inp.read(scratch, 0, minOf(scratch.size.toLong(), remaining).toInt())
                    if (n <= 0) throw EOFException("Cannot seek to resume offset")
                    remaining -= n
                }
            }
        }

        private fun computeSha256(openStream: () -> InputStream?): String? {
            val stream = openStream() ?: return null
            return stream.use { inp ->
                val md = MessageDigest.getInstance("SHA-256")
                val buf = ByteArray(WireProtocol.FILE_CHUNK_SIZE)
                while (true) {
                    val n = inp.read(buf)
                    if (n <= 0) break
                    md.update(buf, 0, n)
                }
                md.digest().joinToString("") { "%02X".format(it) }
            }
        }

        private fun randomAlphaNum(len: Int): String {
            val chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789"
            val rng = SecureRandom()
            return buildString(len) {
                repeat(len) { append(chars[rng.nextInt(chars.length)]) }
            }
        }
    }
}
