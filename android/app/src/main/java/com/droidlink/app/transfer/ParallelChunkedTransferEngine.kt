package com.droidlink.app.transfer

import android.content.Context
import android.os.Environment
import com.droidlink.app.protocol.ChunkedTransferAcceptPayload
import com.droidlink.app.protocol.ChunkedTransferChunkAckPayload
import com.droidlink.app.protocol.ChunkedTransferCompletePayload
import com.droidlink.app.protocol.ChunkedTransferOfferPayload
import com.droidlink.app.protocol.ChunkedTransferPausePayload
import com.droidlink.app.protocol.ChunkedTransferResumeBitmapPayload
import com.droidlink.app.protocol.ChunkedTransferResumeQueryPayload
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.transfer.db.TransferChunkEntity
import com.droidlink.app.transfer.db.TransferHistoryRepository
import com.droidlink.app.transfer.db.TransferRecordEntity
import com.droidlink.app.transfer.db.TransferStatus
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.RandomAccessFile
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLServerSocketFactory
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

data class ChunkSpec(
    val index: Int,
    val offsetBytes: Long,
    val lengthBytes: Int
)

data class ChunkTransferPlan(
    val useParallelChunking: Boolean,
    val chunkSizeBytes: Int,
    val parallelStreams: Int,
    val chunks: List<ChunkSpec>
)

data class TransferTelemetry(
    val transferId: String,
    val bytesTransferred: Long,
    val totalBytes: Long,
    val verifiedChunks: Int,
    val totalChunks: Int,
    val speedBytesPerSec: Long,
    val etaSeconds: Long,
    val activeStreams: Int
)

/**
 * Pure chunk planning, SHA-256 verification, and sliding-window telemetry math.
 */
object ChunkTransferPlanner {
    const val CHUNKED_THRESHOLD_BYTES: Long = 5L * 1024L * 1024L // > 5 MB
    const val CHUNK_SIZE_2MB: Int = 2 * 1024 * 1024
    const val CHUNK_SIZE_4MB: Int = 4 * 1024 * 1024
    const val MIN_PARALLEL_STREAMS: Int = 4
    const val MAX_PARALLEL_STREAMS: Int = 6
    const val DEFAULT_CHUNK_DATA_PORT: Int = 47926
    val FRAME_MAGIC: ByteArray = byteArrayOf('D'.code.toByte(), 'L'.code.toByte(), 'K'.code.toByte(), '2'.code.toByte())
    const val ACK_OK: Byte = 0x01
    const val ACK_CHECKSUM_MISMATCH: Byte = 0x02

    fun planForSize(totalBytes: Long, forcedChunkSizeBytes: Int? = null, forcedStreams: Int? = null): ChunkTransferPlan {
        if (totalBytes <= 0L) {
            return ChunkTransferPlan(false, CHUNK_SIZE_2MB, 1, emptyList())
        }
        val useChunked = totalBytes > CHUNKED_THRESHOLD_BYTES || forcedChunkSizeBytes != null
        val chunkSize = forcedChunkSizeBytes?.coerceIn(256 * 1024, CHUNK_SIZE_4MB)
            ?: when {
                totalBytes > 100L * 1024L * 1024L -> CHUNK_SIZE_4MB
                else -> CHUNK_SIZE_2MB
            }

        val chunks = mutableListOf<ChunkSpec>()
        var offset = 0L
        var index = 0
        while (offset < totalBytes) {
            val len = minOf(chunkSize.toLong(), totalBytes - offset).toInt()
            chunks.add(ChunkSpec(index = index, offsetBytes = offset, lengthBytes = len))
            offset += len
            index++
        }

        val desiredStreams = forcedStreams ?: when {
            !useChunked -> 1
            totalBytes > 250L * 1024L * 1024L -> 6
            totalBytes > 50L * 1024L * 1024L -> 5
            else -> 4
        }
        val streams = if (useChunked) {
            desiredStreams.coerceIn(MIN_PARALLEL_STREAMS, MAX_PARALLEL_STREAMS).coerceAtMost(chunks.size.coerceAtLeast(1))
        } else {
            1
        }

        return ChunkTransferPlan(
            useParallelChunking = useChunked,
            chunkSizeBytes = chunkSize,
            parallelStreams = streams,
            chunks = chunks
        )
    }

    fun sha256Hex(bytes: ByteArray, length: Int = bytes.size): String {
        val md = MessageDigest.getInstance("SHA-256")
        md.update(bytes, 0, length)
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    fun sha256FileHex(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(128 * 1024)
        FileInputStream(file).use { fis ->
            while (true) {
                val n = fis.read(buf)
                if (n <= 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    fun computeEtaSeconds(remainingBytes: Long, speedBytesPerSec: Long): Long {
        if (remainingBytes <= 0L || speedBytesPerSec <= 0L) return 0L
        return (remainingBytes + speedBytesPerSec - 1L) / speedBytesPerSec
    }
}

/**
 * Parallel Multi-Stream Chunked File Transfer Engine (4–6 concurrent mTLS streams, 2 MB–4 MB chunks)
 * with per-chunk SHA-256 verification, Room DB persistence, automatic pause/resume on network drops,
 * and live aggregate speed/ETA telemetry.
 */
class ParallelChunkedTransferEngine(
    context: Context,
    private val repository: TransferHistoryRepository,
    private val router: DroidLinkTransportRouter,
    private val sslSocketFactoryProvider: () -> SSLSocketFactory,
    private val sslServerSocketFactoryProvider: () -> SSLServerSocketFactory,
    private val peerHostProvider: () -> String?,
    private val saveDirProvider: () -> File = { defaultSaveDir(context) },
    private val preferredDataPort: Int = ChunkTransferPlanner.DEFAULT_CHUNK_DATA_PORT,
    private val fallbackHostsProvider: () -> List<String> = { emptyList() }
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override val handledTypes: Set<String> = setOf(
        MessageTypes.CHUNKED_TRANSFER_OFFER,
        MessageTypes.CHUNKED_TRANSFER_ACCEPT,
        MessageTypes.CHUNKED_TRANSFER_RESUME_QUERY,
        MessageTypes.CHUNKED_TRANSFER_RESUME_BITMAP,
        MessageTypes.CHUNKED_TRANSFER_CHUNK_ACK,
        MessageTypes.CHUNKED_TRANSFER_PAUSE,
        MessageTypes.CHUNKED_TRANSFER_COMPLETE
    )

    private val _activeTelemetry = MutableStateFlow<Map<String, TransferTelemetry>>(emptyMap())
    val activeTelemetry: StateFlow<Map<String, TransferTelemetry>> = _activeTelemetry.asStateFlow()

    private val pendingAccepts = ConcurrentHashMap<String, CompletableDeferred<ChunkedTransferAcceptPayload>>()
    private val pendingResumeBitmaps = ConcurrentHashMap<String, CompletableDeferred<Set<Int>>>()
    private val activeJobs = ConcurrentHashMap<String, Job>()
    private val pausedFlags = ConcurrentHashMap<String, AtomicBoolean>()
    private val inboundPartFiles = ConcurrentHashMap<String, File>()
    private val inboundFinalTargets = ConcurrentHashMap<String, File>()
    private val inboundExpectedMeta = ConcurrentHashMap<String, ChunkedTransferOfferPayload>()
    private val inboundWriteLocks = ConcurrentHashMap<String, Any>()

    @Volatile private var serverSocket: SSLServerSocket? = null
    @Volatile private var serverJob: Job? = null
    @Volatile var boundDataPort: Int = preferredDataPort
        private set

    @Volatile
    var onInboundFileCompleted: ((transferId: String, file: File, sha256Hex: String) -> Unit)? = null

    @Volatile
    var bandwidthQosController: BandwidthQosController? = null

    fun observeHistory(query: String = ""): Flow<List<TransferRecordEntity>> =
        repository.observeHistory(query)

    fun startServer() {
        if (serverJob?.isActive == true) return
        serverJob = scope.launch {
            val ss = runCatching {
                (sslServerSocketFactoryProvider().createServerSocket(preferredDataPort) as SSLServerSocket)
            }.getOrElse {
                (sslServerSocketFactoryProvider().createServerSocket(0) as SSLServerSocket)
            }
            com.macconnect.app.security.IdentityStore.configureTls13(ss)
            ss.needClientAuth = true
            serverSocket = ss
            boundDataPort = ss.localPort

            while (isActive && !ss.isClosed) {
                val client = runCatching { ss.accept() as SSLSocket }.getOrNull() ?: continue
                launch { handleInboundChunkStream(client) }
            }
        }
    }

    fun stopServer() {
        serverJob?.cancel()
        serverJob = null
        runCatching { serverSocket?.close() }
        serverSocket = null
        activeJobs.values.forEach { it.cancel() }
        activeJobs.clear()
    }

    /**
     * Starts or resumes a multi-stream chunked outbound file transfer.
     */
    fun startOutboundFile(
        file: File,
        mimeType: String,
        peerDeviceId: String,
        peerName: String,
        senderName: String,
        existingTransferId: String? = null,
        explicitPeerHost: String? = null,
        explicitDataPort: Int? = null,
        forcedChunkSizeBytes: Int? = null,
        forcedStreams: Int? = null,
        relativePath: String? = null
    ): String {
        val transferId = existingTransferId ?: UUID.randomUUID().toString()
        val pauseFlag = pausedFlags.computeIfAbsent(transferId) { AtomicBoolean(false) }
        pauseFlag.set(false)

        val job = scope.launch {
            runOutboundTransfer(
                transferId = transferId,
                file = file,
                mimeType = mimeType,
                peerDeviceId = peerDeviceId,
                peerName = peerName,
                senderName = senderName,
                explicitPeerHost = explicitPeerHost,
                explicitDataPort = explicitDataPort,
                forcedChunkSizeBytes = forcedChunkSizeBytes,
                forcedStreams = forcedStreams,
                pauseFlag = pauseFlag,
                relativePath = relativePath
            )
        }
        activeJobs[transferId] = job
        return transferId
    }

    fun pauseTransfer(transferId: String, notifyPeer: Boolean = true) {
        pausedFlags.computeIfAbsent(transferId) { AtomicBoolean(true) }.set(true)
        activeJobs.remove(transferId)?.cancel()
        scope.launch {
            val rec = repository.getById(transferId) ?: return@launch
            repository.updateProgress(
                transferId = transferId,
                status = TransferStatus.PAUSED,
                bytesTransferred = rec.bytesTransferred,
                verifiedChunks = rec.verifiedChunks,
                speedBytesPerSec = 0L,
                etaSeconds = 0L,
                errorMessage = "Paused"
            )
            removeTelemetry(transferId)
            if (notifyPeer) {
                runCatching {
                    router.send(
                        type = MessageTypes.CHUNKED_TRANSFER_PAUSE,
                        payload = ChunkedTransferPausePayload(transferId, paused = true, reason = "User paused"),
                        serializer = ChunkedTransferPausePayload.serializer(),
                        targetDeviceId = rec.peerDeviceId.ifBlank { null }
                    )
                }
            }
        }
    }

    fun resumeOrRetryTransfer(transferId: String, senderName: String) {
        scope.launch {
            val rec = repository.getById(transferId) ?: return@launch
            val file = File(rec.localPath)
            if (rec.direction == "OUTBOUND" && file.exists()) {
                startOutboundFile(
                    file = file,
                    mimeType = rec.mimeType,
                    peerDeviceId = rec.peerDeviceId,
                    peerName = rec.peerName,
                    senderName = senderName,
                    existingTransferId = rec.transferId
                )
            } else if (rec.direction == "INBOUND") {
                val verified = repository.getVerifiedChunkIndices(transferId).sorted()
                runCatching {
                    router.send(
                        type = MessageTypes.CHUNKED_TRANSFER_RESUME_BITMAP,
                        payload = ChunkedTransferResumeBitmapPayload(
                            transferId = transferId,
                            verifiedChunkIndices = verified,
                            totalChunks = rec.totalChunks
                        ),
                        serializer = ChunkedTransferResumeBitmapPayload.serializer(),
                        targetDeviceId = rec.peerDeviceId.ifBlank { null }
                    )
                }
            }
        }
    }

    /**
     * Called when connectivity drops: gracefully pauses all running transfers so they resume from the last verified chunk.
     */
    fun onNetworkDropped() {
        val ids = activeJobs.keys.toList()
        ids.forEach { id ->
            pausedFlags.computeIfAbsent(id) { AtomicBoolean(true) }.set(true)
            activeJobs.remove(id)?.cancel()
            scope.launch {
                val rec = repository.getById(id) ?: return@launch
                if (rec.status == TransferStatus.RUNNING) {
                    repository.updateProgress(
                        transferId = id,
                        status = TransferStatus.PAUSED,
                        bytesTransferred = rec.bytesTransferred,
                        verifiedChunks = rec.verifiedChunks,
                        speedBytesPerSec = 0L,
                        etaSeconds = 0L,
                        errorMessage = "Waiting for network to resume"
                    )
                }
                removeTelemetry(id)
            }
        }
    }

    fun onNetworkRestored(senderName: String) {
        scope.launch {
            val resumable = repository.getResumableTransfers()
            for (rec in resumable) {
                if (rec.status == TransferStatus.PAUSED &&
                    rec.errorMessage == "Waiting for network to resume" &&
                    rec.direction == "OUTBOUND"
                ) {
                    resumeOrRetryTransfer(rec.transferId, senderName)
                }
            }
        }
    }

    private suspend fun runOutboundTransfer(
        transferId: String,
        file: File,
        mimeType: String,
        peerDeviceId: String,
        peerName: String,
        senderName: String,
        explicitPeerHost: String?,
        explicitDataPort: Int?,
        forcedChunkSizeBytes: Int?,
        forcedStreams: Int?,
        pauseFlag: AtomicBoolean,
        relativePath: String? = null
    ) {
        if (!file.exists() || !file.isFile) {
            return
        }
        val totalBytes = file.length()
        val plan = ChunkTransferPlanner.planForSize(totalBytes, forcedChunkSizeBytes, forcedStreams)
        val fileSha = ChunkTransferPlanner.sha256FileHex(file)
        val existingVerifiedLocal = repository.getVerifiedChunkIndices(transferId)

        val record = TransferRecordEntity(
            transferId = transferId,
            fileName = file.name,
            mimeType = mimeType,
            direction = "OUTBOUND",
            peerDeviceId = peerDeviceId,
            peerName = peerName,
            localPath = file.absolutePath,
            totalBytes = totalBytes,
            bytesTransferred = existingVerifiedLocal.sumOf { idx -> plan.chunks.getOrNull(idx)?.lengthBytes?.toLong() ?: 0L },
            chunkSizeBytes = plan.chunkSizeBytes,
            totalChunks = plan.chunks.size,
            verifiedChunks = existingVerifiedLocal.size,
            parallelStreams = plan.parallelStreams,
            fileSha256 = fileSha,
            status = TransferStatus.RUNNING
        )
        repository.upsertRecord(record)
        repository.upsertChunks(
            plan.chunks.map { spec ->
                TransferChunkEntity(
                    transferId = transferId,
                    chunkIndex = spec.index,
                    offsetBytes = spec.offsetBytes,
                    lengthBytes = spec.lengthBytes,
                    sha256Hex = "",
                    verified = spec.index in existingVerifiedLocal
                )
            }
        )

        val candidateHosts = buildList {
            val primary = explicitPeerHost ?: peerHostProvider()
            if (!primary.isNullOrBlank()) add(primary)
            fallbackHostsProvider().forEach { h ->
                if (h.isNotBlank() && h !in this) add(h)
            }
        }
        if (candidateHosts.isEmpty()) {
            repository.updateProgress(
                transferId, TransferStatus.FAILED, record.bytesTransferred,
                record.verifiedChunks, 0L, 0L,
                "Mac IP unavailable. Connect both devices to the same Wi-Fi network and retry."
            )
            return
        }

        // Negotiate accept & remote verified chunk bitmap unless direct data port override is supplied (for direct loopback test)
        var targetDataPort = explicitDataPort ?: ChunkTransferPlanner.DEFAULT_CHUNK_DATA_PORT
        var remoteVerified = existingVerifiedLocal
        var streamCount = plan.parallelStreams

        if (explicitDataPort == null) {
            val acceptDeferred = CompletableDeferred<ChunkedTransferAcceptPayload>()
            pendingAccepts[transferId] = acceptDeferred
            runCatching {
                router.send(
                    type = MessageTypes.CHUNKED_TRANSFER_OFFER,
                    payload = ChunkedTransferOfferPayload(
                        transferId = transferId,
                        fileName = file.name,
                        mimeType = mimeType,
                        totalBytes = totalBytes,
                        chunkSizeBytes = plan.chunkSizeBytes,
                        totalChunks = plan.chunks.size,
                        parallelStreams = plan.parallelStreams,
                        fileSha256 = fileSha,
                        dataPort = boundDataPort,
                        senderName = senderName,
                        relativePath = relativePath
                    ),
                    serializer = ChunkedTransferOfferPayload.serializer(),
                    targetDeviceId = peerDeviceId.ifBlank { null }
                )
            }
            val accept = withTimeoutOrNull(12_000L) { acceptDeferred.await() }
            pendingAccepts.remove(transferId)
            if (accept == null || !accept.accepted) {
                repository.updateProgress(
                    transferId,
                    if (accept == null) TransferStatus.PAUSED else TransferStatus.CANCELLED,
                    record.bytesTransferred,
                    record.verifiedChunks,
                    0L,
                    0L,
                    accept?.reason ?: "Peer did not accept transfer in time"
                )
                return
            }
            targetDataPort = accept.dataPort
            streamCount = minOf(plan.parallelStreams, accept.maxParallelStreams.coerceIn(1, ChunkTransferPlanner.MAX_PARALLEL_STREAMS))
            remoteVerified = existingVerifiedLocal + accept.verifiedChunkIndices.toSet()
        }

        val remainingQueue = ConcurrentLinkedQueue<ChunkSpec>()
        plan.chunks.filter { it.index !in remoteVerified }.forEach { remainingQueue.add(it) }

        val bytesSentAtomic = AtomicLong(
            plan.chunks.filter { it.index in remoteVerified }.sumOf { it.lengthBytes.toLong() }
        )
        val verifiedCountAtomic = AtomicInteger(remoteVerified.size)
        val startTimeMs = System.currentTimeMillis()
        val initialBytes = bytesSentAtomic.get()
        val encounteredNetworkError = AtomicBoolean(false)
        val failureReason = java.util.concurrent.atomic.AtomicReference<String?>(null)

        fun openConnectedStreamSocket(): SSLSocket {
            var lastEx: Exception? = null
            for (hostCandidate in candidateHosts) {
                val timeoutMs = if (hostCandidate == "127.0.0.1" && candidateHosts.size > 1) 2_500 else 10_000
                var attemptSocket: SSLSocket? = null
                try {
                    attemptSocket = (sslSocketFactoryProvider().createSocket() as SSLSocket).apply {
                        com.macconnect.app.security.IdentityStore.configureTls13(this)
                        tcpNoDelay = true
                        sendBufferSize = 512 * 1024
                        soTimeout = 10_000
                        connect(InetSocketAddress(hostCandidate, targetDataPort), timeoutMs)
                        startHandshake()
                    }
                    return attemptSocket
                } catch (ex: Exception) {
                    runCatching { attemptSocket?.close() }
                    lastEx = ex
                }
            }
            val tried = candidateHosts.joinToString(", ") { "$it:$targetDataPort" }
            throw java.io.IOException(
                "Could not connect to Mac transfer port ($tried): ${lastEx?.message ?: "timed out (10s)"}",
                lastEx
            )
        }

        try {
            coroutineScope {
                val workers = (0 until streamCount.coerceAtLeast(1)).map {
                    async(Dispatchers.IO) {
                        var socket: SSLSocket? = null
                        var out: DataOutputStream? = null
                        var input: DataInputStream? = null
                        try {
                            socket = openConnectedStreamSocket()
                            out = DataOutputStream(BufferedOutputStream(socket.outputStream, 128 * 1024))
                            input = DataInputStream(BufferedInputStream(socket.inputStream, 4096))

                            RandomAccessFile(file, "r").use { raf ->
                                while (isActive && !pauseFlag.get() && !encounteredNetworkError.get()) {
                                    val spec = remainingQueue.poll() ?: break
                                    val chunkBytes = ByteArray(spec.lengthBytes)
                                    raf.seek(spec.offsetBytes)
                                    raf.readFully(chunkBytes)
                                    val sha = ChunkTransferPlanner.sha256Hex(chunkBytes)

                                    var acked = false
                                    var attempts = 0
                                    while (!acked && attempts < 2 && !pauseFlag.get()) {
                                        attempts++
                                        bandwidthQosController?.acquireBytes(spec.lengthBytes)
                                        writeChunkFrame(out, transferId, spec, sha, chunkBytes)
                                        out.flush()
                                        val status = input.readByte()
                                        val ackIdx = input.readInt()
                                        if (status == ChunkTransferPlanner.ACK_OK && ackIdx == spec.index) {
                                            acked = true
                                        }
                                    }
                                    if (!acked) {
                                        throw IllegalStateException("Chunk ${spec.index} checksum rejected")
                                    }

                                    repository.markChunkVerified(
                                        transferId = transferId,
                                        chunkIndex = spec.index,
                                        offsetBytes = spec.offsetBytes,
                                        lengthBytes = spec.lengthBytes,
                                        sha256Hex = sha
                                    )
                                    val newBytes = bytesSentAtomic.addAndGet(spec.lengthBytes.toLong())
                                    val newVerified = verifiedCountAtomic.incrementAndGet()
                                    val elapsedMs = (System.currentTimeMillis() - startTimeMs).coerceAtLeast(1L)
                                    val deltaBytes = (newBytes - initialBytes).coerceAtLeast(0L)
                                    val speed = (deltaBytes * 1000L) / elapsedMs
                                    val eta = ChunkTransferPlanner.computeEtaSeconds(totalBytes - newBytes, speed)

                                    updateTelemetry(
                                        TransferTelemetry(
                                            transferId = transferId,
                                            bytesTransferred = newBytes,
                                            totalBytes = totalBytes,
                                            verifiedChunks = newVerified,
                                            totalChunks = plan.chunks.size,
                                            speedBytesPerSec = speed,
                                            etaSeconds = eta,
                                            activeStreams = streamCount
                                        )
                                    )
                                    repository.updateProgress(
                                        transferId = transferId,
                                        status = TransferStatus.RUNNING,
                                        bytesTransferred = newBytes,
                                        verifiedChunks = newVerified,
                                        speedBytesPerSec = speed,
                                        etaSeconds = eta
                                    )
                                }
                            }
                        } catch (ex: Exception) {
                            if (!pauseFlag.get()) {
                                failureReason.compareAndSet(
                                    null,
                                    ex.message ?: "Transfer timed out (10s) — verify Mac is reachable on Wi-Fi"
                                )
                                encounteredNetworkError.set(true)
                            }
                        } finally {
                            runCatching { out?.close() }
                            runCatching { input?.close() }
                            runCatching { socket?.close() }
                        }
                    }
                }
                workers.awaitAll()
            }

            if (pauseFlag.get() || encounteredNetworkError.get()) {
                repository.updateProgress(
                    transferId = transferId,
                    status = TransferStatus.PAUSED,
                    bytesTransferred = bytesSentAtomic.get(),
                    verifiedChunks = verifiedCountAtomic.get(),
                    speedBytesPerSec = 0L,
                    etaSeconds = 0L,
                    errorMessage = if (encounteredNetworkError.get()) {
                        failureReason.get() ?: "Network interrupted — tap Retry to resume"
                    } else {
                        "Paused"
                    }
                )
            } else if (verifiedCountAtomic.get() >= plan.chunks.size) {
                repository.markCompleted(transferId, file.absolutePath)
                runCatching {
                    router.send(
                        type = MessageTypes.CHUNKED_TRANSFER_COMPLETE,
                        payload = ChunkedTransferCompletePayload(
                            transferId = transferId,
                            success = true,
                            savedPath = file.absolutePath,
                            fileSha256 = fileSha
                        ),
                        serializer = ChunkedTransferCompletePayload.serializer(),
                        targetDeviceId = peerDeviceId.ifBlank { null }
                    )
                }
            }
        } finally {
            removeTelemetry(transferId)
            activeJobs.remove(transferId)
        }
    }

    /**
     * Registers an inbound chunked transfer target (used both by control-plane offer handler and tests).
     */
    suspend fun prepareInboundTransfer(offer: ChunkedTransferOfferPayload, peerDeviceId: String): List<Int> {
        inboundExpectedMeta[offer.transferId] = offer
        val saveDir = saveDirProvider().apply { mkdirs() }
        val safeName = offer.fileName.replace(Regex("[/\\\\:*?\"<>|]"), "_").ifBlank { "transfer.bin" }
        val partFile = File(saveDir, ".${offer.transferId}.part")
        val finalFile = File(saveDir, safeName)
        if (!partFile.exists()) {
            RandomAccessFile(partFile, "rw").use { it.setLength(offer.totalBytes) }
        }
        inboundPartFiles[offer.transferId] = partFile
        inboundFinalTargets[offer.transferId] = finalFile

        val verified = repository.getVerifiedChunkIndices(offer.transferId)
        val verifiedBytes = verified.size.toLong() * offer.chunkSizeBytes.toLong()
        repository.upsertRecord(
            TransferRecordEntity(
                transferId = offer.transferId,
                fileName = safeName,
                mimeType = offer.mimeType,
                direction = "INBOUND",
                peerDeviceId = peerDeviceId,
                peerName = offer.senderName,
                localPath = finalFile.absolutePath,
                totalBytes = offer.totalBytes,
                bytesTransferred = verifiedBytes.coerceAtMost(offer.totalBytes),
                chunkSizeBytes = offer.chunkSizeBytes,
                totalChunks = offer.totalChunks,
                verifiedChunks = verified.size,
                parallelStreams = offer.parallelStreams,
                fileSha256 = offer.fileSha256,
                status = TransferStatus.RUNNING
            )
        )
        return verified.sorted()
    }

    private suspend fun handleInboundChunkStream(socket: SSLSocket) {
        try {
            socket.soTimeout = 30_000
            socket.startHandshake()
            val input = DataInputStream(BufferedInputStream(socket.inputStream, 128 * 1024))
            val out = DataOutputStream(BufferedOutputStream(socket.outputStream, 4096))

            val magic = ByteArray(4)
            while (true) {
                try {
                    input.readFully(magic)
                } catch (_: Exception) {
                    break
                }
                if (!magic.contentEquals(ChunkTransferPlanner.FRAME_MAGIC)) break

                val idLen = input.readUnsignedShort()
                val idBytes = ByteArray(idLen).also { input.readFully(it) }
                val transferId = String(idBytes, StandardCharsets.UTF_8)
                val chunkIndex = input.readInt()
                val offsetBytes = input.readLong()
                val lengthBytes = input.readInt()
                val shaLen = input.readUnsignedShort()
                val shaBytes = ByteArray(shaLen).also { input.readFully(it) }
                val expectedSha = String(shaBytes, StandardCharsets.UTF_8)

                if (lengthBytes <= 0 || lengthBytes > ChunkTransferPlanner.CHUNK_SIZE_4MB) {
                    out.writeByte(ChunkTransferPlanner.ACK_CHECKSUM_MISMATCH.toInt())
                    out.writeInt(chunkIndex)
                    out.flush()
                    break
                }

                val payload = ByteArray(lengthBytes)
                input.readFully(payload)
                val actualSha = ChunkTransferPlanner.sha256Hex(payload)

                if (!actualSha.equals(expectedSha, ignoreCase = true)) {
                    out.writeByte(ChunkTransferPlanner.ACK_CHECKSUM_MISMATCH.toInt())
                    out.writeInt(chunkIndex)
                    out.flush()
                    continue
                }

                val partFile = inboundPartFiles[transferId]
                if (partFile == null) {
                    out.writeByte(ChunkTransferPlanner.ACK_CHECKSUM_MISMATCH.toInt())
                    out.writeInt(chunkIndex)
                    out.flush()
                    break
                }

                val writeLock = inboundWriteLocks.computeIfAbsent(transferId) { Any() }
                synchronized(writeLock) {
                    RandomAccessFile(partFile, "rw").use { raf ->
                        raf.channel.write(ByteBuffer.wrap(payload), offsetBytes)
                    }
                }

                val totalVerifiedBytes = repository.markChunkVerified(
                    transferId = transferId,
                    chunkIndex = chunkIndex,
                    offsetBytes = offsetBytes,
                    lengthBytes = lengthBytes,
                    sha256Hex = actualSha
                )
                val verifiedCount = repository.getVerifiedChunkIndices(transferId).size
                val meta = inboundExpectedMeta[transferId]

                out.writeByte(ChunkTransferPlanner.ACK_OK.toInt())
                out.writeInt(chunkIndex)
                out.flush()

                if (meta != null) {
                    if (verifiedCount >= meta.totalChunks) {
                        val finalTarget = resolveUniqueTarget(inboundFinalTargets[transferId] ?: File(saveDirProvider(), meta.fileName))
                        val finalSha = ChunkTransferPlanner.sha256FileHex(partFile)
                        if (meta.fileSha256.isBlank() || finalSha.equals(meta.fileSha256, ignoreCase = true)) {
                            partFile.renameTo(finalTarget)
                            repository.markCompleted(transferId, finalTarget.absolutePath)
                            inboundPartFiles.remove(transferId)
                            inboundExpectedMeta.remove(transferId)
                            removeTelemetry(transferId)
                            onInboundFileCompleted?.invoke(transferId, finalTarget, finalSha)
                        } else {
                            repository.updateProgress(
                                transferId, TransferStatus.FAILED, totalVerifiedBytes,
                                verifiedCount, 0L, 0L, "Final file SHA-256 mismatch"
                            )
                        }
                    } else {
                        repository.updateProgress(
                            transferId = transferId,
                            status = TransferStatus.RUNNING,
                            bytesTransferred = totalVerifiedBytes,
                            verifiedChunks = verifiedCount,
                            speedBytesPerSec = 0L,
                            etaSeconds = 0L
                        )
                    }
                }
            }
        } catch (_: Exception) {
        } finally {
            runCatching { socket.close() }
        }
    }

    override suspend fun handle(envelope: RawWireEnvelope) {
        when (envelope.type) {
            MessageTypes.CHUNKED_TRANSFER_OFFER -> {
                val offer = ProtocolCodec.decodePayload(envelope, ChunkedTransferOfferPayload.serializer())
                if (serverJob?.isActive != true) startServer()
                val verified = prepareInboundTransfer(offer, envelope.deviceId)
                router.send(
                    type = MessageTypes.CHUNKED_TRANSFER_ACCEPT,
                    payload = ChunkedTransferAcceptPayload(
                        transferId = offer.transferId,
                        accepted = true,
                        dataPort = boundDataPort,
                        maxParallelStreams = ChunkTransferPlanner.MAX_PARALLEL_STREAMS,
                        verifiedChunkIndices = verified
                    ),
                    serializer = ChunkedTransferAcceptPayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.CHUNKED_TRANSFER_ACCEPT -> {
                val accept = ProtocolCodec.decodePayload(envelope, ChunkedTransferAcceptPayload.serializer())
                pendingAccepts[accept.transferId]?.complete(accept)
            }

            MessageTypes.CHUNKED_TRANSFER_RESUME_QUERY -> {
                val query = ProtocolCodec.decodePayload(envelope, ChunkedTransferResumeQueryPayload.serializer())
                val rec = repository.getById(query.transferId)
                val verified = repository.getVerifiedChunkIndices(query.transferId).sorted()
                router.send(
                    type = MessageTypes.CHUNKED_TRANSFER_RESUME_BITMAP,
                    payload = ChunkedTransferResumeBitmapPayload(
                        transferId = query.transferId,
                        verifiedChunkIndices = verified,
                        totalChunks = rec?.totalChunks ?: 0
                    ),
                    serializer = ChunkedTransferResumeBitmapPayload.serializer(),
                    targetDeviceId = envelope.deviceId
                )
            }

            MessageTypes.CHUNKED_TRANSFER_RESUME_BITMAP -> {
                val bitmap = ProtocolCodec.decodePayload(envelope, ChunkedTransferResumeBitmapPayload.serializer())
                pendingResumeBitmaps[bitmap.transferId]?.complete(bitmap.verifiedChunkIndices.toSet())
            }

            MessageTypes.CHUNKED_TRANSFER_CHUNK_ACK -> {
                val ack = ProtocolCodec.decodePayload(envelope, ChunkedTransferChunkAckPayload.serializer())
                if (ack.verified) {
                    val rec = repository.getById(ack.transferId)
                    if (rec != null) {
                        repository.updateProgress(
                            transferId = ack.transferId,
                            status = TransferStatus.RUNNING,
                            bytesTransferred = ack.bytesVerifiedTotal,
                            verifiedChunks = (rec.verifiedChunks + 1).coerceAtMost(rec.totalChunks),
                            speedBytesPerSec = rec.speedBytesPerSec,
                            etaSeconds = rec.etaSeconds
                        )
                    }
                }
            }

            MessageTypes.CHUNKED_TRANSFER_PAUSE -> {
                val pause = ProtocolCodec.decodePayload(envelope, ChunkedTransferPausePayload.serializer())
                if (pause.paused) {
                    pauseTransfer(pause.transferId, notifyPeer = false)
                }
            }

            MessageTypes.CHUNKED_TRANSFER_COMPLETE -> {
                val done = ProtocolCodec.decodePayload(envelope, ChunkedTransferCompletePayload.serializer())
                if (done.success) {
                    val rec = repository.getById(done.transferId)
                    repository.markCompleted(done.transferId, done.savedPath ?: rec?.localPath.orEmpty())
                }
            }
        }
    }

    private fun writeChunkFrame(
        out: DataOutputStream,
        transferId: String,
        spec: ChunkSpec,
        sha256Hex: String,
        payload: ByteArray
    ) {
        val idBytes = transferId.toByteArray(StandardCharsets.UTF_8)
        val shaBytes = sha256Hex.toByteArray(StandardCharsets.UTF_8)
        out.write(ChunkTransferPlanner.FRAME_MAGIC)
        out.writeShort(idBytes.size)
        out.write(idBytes)
        out.writeInt(spec.index)
        out.writeLong(spec.offsetBytes)
        out.writeInt(spec.lengthBytes)
        out.writeShort(shaBytes.size)
        out.write(shaBytes)
        out.write(payload)
    }

    private fun updateTelemetry(telemetry: TransferTelemetry) {
        _activeTelemetry.value = _activeTelemetry.value + (telemetry.transferId to telemetry)
    }

    private fun removeTelemetry(transferId: String) {
        _activeTelemetry.value = _activeTelemetry.value - transferId
    }

    private fun resolveUniqueTarget(candidate: File): File {
        if (!candidate.exists()) return candidate
        val base = candidate.nameWithoutExtension
        val ext = candidate.extension.takeIf { it.isNotEmpty() }?.let { ".$it" } ?: ""
        var counter = 1
        while (true) {
            val next = File(candidate.parentFile, "$base ($counter)$ext")
            if (!next.exists()) return next
            counter++
        }
    }

    companion object {
        fun defaultSaveDir(context: Context): File {
            val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            val dir = File(downloads, "DroidLink")
            return if (dir.exists() || dir.mkdirs()) dir else File(context.filesDir, "DroidLink").apply { mkdirs() }
        }
    }
}
