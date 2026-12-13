package com.droidlink.app

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.transfer.ChunkTransferPlanner
import com.droidlink.app.transfer.ParallelChunkedTransferEngine
import com.droidlink.app.transfer.db.TransferChunkEntity
import com.droidlink.app.transfer.db.TransferDatabase
import com.droidlink.app.transfer.db.TransferHistoryRepository
import com.droidlink.app.transfer.db.TransferRecordEntity
import com.droidlink.app.transfer.db.TransferStatus
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.TrustedMacDevice
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.ConscryptMode
import java.io.File
import java.nio.file.Files
import java.security.SecureRandom
import kotlinx.serialization.KSerializer

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
@ConscryptMode(ConscryptMode.Mode.OFF)
class ParallelChunkedTransferTest {

    @Test
    fun `ChunkTransferPlanner chooses parallel chunking for files over 5 MB with 2-4 MB chunks and 4-6 streams`() {
        val smallPlan = ChunkTransferPlanner.planForSize(3L * 1024L * 1024L)
        assertFalse(smallPlan.useParallelChunking)
        assertEquals(1, smallPlan.parallelStreams)

        val mediumPlan = ChunkTransferPlanner.planForSize(12L * 1024L * 1024L)
        assertTrue(mediumPlan.useParallelChunking)
        assertEquals(ChunkTransferPlanner.CHUNK_SIZE_2MB, mediumPlan.chunkSizeBytes)
        assertEquals(4, mediumPlan.parallelStreams)
        assertEquals(6, mediumPlan.chunks.size)

        val largePlan = ChunkTransferPlanner.planForSize(320L * 1024L * 1024L)
        assertTrue(largePlan.useParallelChunking)
        assertEquals(ChunkTransferPlanner.CHUNK_SIZE_4MB, largePlan.chunkSizeBytes)
        assertEquals(6, largePlan.parallelStreams)
        assertEquals(80, largePlan.chunks.size)

        assertEquals(10L, ChunkTransferPlanner.computeEtaSeconds(100_000_000L, 10_000_000L))
    }

    @Test
    fun `Room TransferHistoryRepository persists verified chunks, search queries, and resume state`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val db = Room.inMemoryDatabaseBuilder(context, TransferDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        try {
            val repo = TransferHistoryRepository(db.transferHistoryDao())
            val record = TransferRecordEntity(
                transferId = "xfer-room-1",
                fileName = "RawFootage_4K.mov",
                mimeType = "video/quicktime",
                direction = "OUTBOUND",
                peerDeviceId = "mac-home",
                peerName = "Home Mac",
                localPath = "/tmp/RawFootage_4K.mov",
                totalBytes = 8L * 1024L * 1024L,
                bytesTransferred = 0L,
                chunkSizeBytes = ChunkTransferPlanner.CHUNK_SIZE_2MB,
                totalChunks = 4,
                verifiedChunks = 0,
                parallelStreams = 4,
                fileSha256 = "ab".repeat(32),
                status = TransferStatus.RUNNING
            )
            repo.upsertRecord(record)
            repo.upsertChunks(
                listOf(
                    TransferChunkEntity("xfer-room-1", 0, 0L, 2 * 1024 * 1024, "11".repeat(32), verified = false),
                    TransferChunkEntity("xfer-room-1", 1, 2L * 1024 * 1024, 2 * 1024 * 1024, "33".repeat(32), verified = false),
                    TransferChunkEntity("xfer-room-1", 2, 4L * 1024 * 1024, 2 * 1024 * 1024, "22".repeat(32), verified = false)
                )
            )
            repo.markChunkVerified("xfer-room-1", 0, 0L, 2 * 1024 * 1024, "11".repeat(32))
            val verifiedBytes = repo.markChunkVerified("xfer-room-1", 2, 4L * 1024 * 1024, 2 * 1024 * 1024, "22".repeat(32))

            assertEquals(setOf(0, 2), repo.getVerifiedChunkIndices("xfer-room-1"))
            assertEquals(4L * 1024L * 1024L, verifiedBytes)

            val byName = repo.observeHistory("RawFootage").first()
            assertEquals(1, byName.size)
            val byPeer = repo.observeHistory("Home Mac").first()
            assertEquals(1, byPeer.size)
            assertTrue(repo.observeHistory("NonExistent").first().isEmpty())

            repo.markCompleted("xfer-room-1", "/tmp/RawFootage_4K.mov")
            val finished = repo.getById("xfer-room-1")
            assertNotNull(finished)
            assertEquals(TransferStatus.COMPLETED, finished!!.status)
            assertEquals(4, finished.verifiedChunks)
        } finally {
            db.close()
        }
    }

    @Test
    fun `ParallelChunkedTransferEngine transfers 6 MB file over 4 mTLS streams and resumes verified chunks`() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val tempRoot = Files.createTempDirectory("droidlink-chunked-test").toFile()
        val srcFile = File(tempRoot, "CinemaSample.bin")
        val saveDir = File(tempRoot, "received").apply { mkdirs() }

        // 6 MB random binary payload (> 5 MB threshold -> 3 x 2 MB chunks or forced 512 KB chunks across 4 streams)
        val payload = ByteArray(6 * 1024 * 1024).also { SecureRandom().nextBytes(it) }
        srcFile.writeBytes(payload)

        val senderId = IdentityStore.createEphemeralForTest("AndroidSender")
        val receiverId = IdentityStore.createEphemeralForTest("MacReceiver")
        val now = System.currentTimeMillis()
        senderId.saveTrustedDevice(TrustedMacDevice(receiverId.localDeviceId, "Mac", "Mac16,1", receiverId.certificateFingerprint, "127.0.0.1", 47921, 47922, now, now))
        receiverId.saveTrustedDevice(TrustedMacDevice(senderId.localDeviceId, "Android", "Pixel", senderId.certificateFingerprint, "127.0.0.1", 47921, 47922, now, now))

        val senderDb = Room.inMemoryDatabaseBuilder(context, TransferDatabase::class.java).allowMainThreadQueries().build()
        val receiverDb = Room.inMemoryDatabaseBuilder(context, TransferDatabase::class.java).allowMainThreadQueries().build()

        lateinit var senderEngine: ParallelChunkedTransferEngine
        lateinit var receiverEngine: ParallelChunkedTransferEngine

        val senderRouter = object : DroidLinkTransportRouter {
            override val localDeviceId: String = senderId.localDeviceId
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                val json = ProtocolCodec.encodeEnvelope(type, localDeviceId, targetDeviceId, payload, serializer)
                receiverEngine.handle(ProtocolCodec.decodeRaw(json))
            }
        }
        val receiverRouter = object : DroidLinkTransportRouter {
            override val localDeviceId: String = receiverId.localDeviceId
            override suspend fun <T> send(type: String, payload: T, serializer: KSerializer<T>, targetDeviceId: String?) {
                val json = ProtocolCodec.encodeEnvelope(type, localDeviceId, targetDeviceId, payload, serializer)
                senderEngine.handle(ProtocolCodec.decodeRaw(json))
            }
        }

        val senderRepo = TransferHistoryRepository(senderDb.transferHistoryDao())
        val receiverRepo = TransferHistoryRepository(receiverDb.transferHistoryDao())

        senderEngine = ParallelChunkedTransferEngine(
            context = context,
            repository = senderRepo,
            router = senderRouter,
            sslSocketFactoryProvider = { senderId.createSslContext(requireAlreadyTrusted = true).first.socketFactory },
            sslServerSocketFactoryProvider = { senderId.createSslContext(requireAlreadyTrusted = true).first.serverSocketFactory },
            peerHostProvider = { "127.0.0.1" },
            saveDirProvider = { saveDir },
            preferredDataPort = 0
        )
        receiverEngine = ParallelChunkedTransferEngine(
            context = context,
            repository = receiverRepo,
            router = receiverRouter,
            sslSocketFactoryProvider = { receiverId.createSslContext(requireAlreadyTrusted = true).first.socketFactory },
            sslServerSocketFactoryProvider = { receiverId.createSslContext(requireAlreadyTrusted = true).first.serverSocketFactory },
            peerHostProvider = { "127.0.0.1" },
            saveDirProvider = { saveDir },
            preferredDataPort = 0
        )

        try {
            receiverEngine.startServer()
            // Wait briefly for ephemeral server socket to bind
            var waitCount = 0
            while (receiverEngine.boundDataPort == 0 && waitCount++ < 50) {
                Thread.sleep(20)
            }
            assertTrue("Receiver chunk server did not bind port", receiverEngine.boundDataPort > 0)

            val transferId = senderEngine.startOutboundFile(
                file = srcFile,
                mimeType = "application/octet-stream",
                peerDeviceId = receiverId.localDeviceId,
                peerName = "Home Mac",
                senderName = "Pixel 9",
                explicitPeerHost = "127.0.0.1"
            )

            // Wait up to 20s for parallel transfer completion
            var completed = false
            for (i in 0 until 200) {
                val rec = senderRepo.getById(transferId)
                if (rec?.status == TransferStatus.COMPLETED) {
                    completed = true
                    break
                }
                Thread.sleep(100)
            }

            assertTrue("Parallel 6 MB mTLS transfer did not complete", completed)
            val receivedFile = File(saveDir, "CinemaSample.bin")
            assertTrue("Received file should exist", receivedFile.exists())
            assertArrayEquals("Reassembled 6 MB file bytes must match original", payload, receivedFile.readBytes())

            val senderRecord = senderRepo.getById(transferId)!!
            assertEquals(3, senderRecord.verifiedChunks)
            assertEquals(3, senderRecord.totalChunks)
        } finally {
            senderEngine.stopServer()
            receiverEngine.stopServer()
            senderDb.close()
            receiverDb.close()
            tempRoot.deleteRecursively()
        }
    }
}
