// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.sync

import android.util.Base64
import androidx.annotation.Keep
import com.droidlink.app.protocol.DeltaBlockSigWireItem
import com.droidlink.app.protocol.DeltaConflictPayload
import com.droidlink.app.protocol.DeltaPatchPayload
import com.droidlink.app.protocol.DeltaPatchWireOp
import com.droidlink.app.protocol.DeltaSigPayload
import java.io.ByteArrayOutputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Locale

class DeltaSyncException(message: String) : IllegalArgumentException(message)

@Keep
data class DeltaBlockSignature(
    val blockIndex: Int,
    val offsetBytes: Long,
    val lengthBytes: Int,
    val weakRollingHash: Long,
    val strongSha256Hex: String
)

@Keep
data class DeltaFileSignature(
    val relativePath: String,
    val blockSizeBytes: Int,
    val totalBytes: Long,
    val fileSha256Hex: String,
    val modifiedMs: Long,
    val revisionId: String,
    val blocks: List<DeltaBlockSignature>
) {
    fun toWirePayload(syncRootId: String): DeltaSigPayload = DeltaSigPayload(
        syncRootId = syncRootId,
        relativePath = relativePath,
        blockSizeBytes = blockSizeBytes,
        totalBytes = totalBytes,
        fileSha256 = fileSha256Hex,
        modifiedMs = modifiedMs,
        revisionId = revisionId,
        blocks = blocks.map {
            DeltaBlockSigWireItem(
                blockIndex = it.blockIndex,
                offsetBytes = it.offsetBytes,
                lengthBytes = it.lengthBytes,
                weakRollingHash = it.weakRollingHash,
                strongSha256 = it.strongSha256Hex
            )
        }
    )

    companion object {
        fun fromWirePayload(payload: DeltaSigPayload): DeltaFileSignature = DeltaFileSignature(
            relativePath = payload.relativePath,
            blockSizeBytes = payload.blockSizeBytes,
            totalBytes = payload.totalBytes,
            fileSha256Hex = payload.fileSha256,
            modifiedMs = payload.modifiedMs,
            revisionId = payload.revisionId,
            blocks = payload.blocks.map {
                DeltaBlockSignature(
                    blockIndex = it.blockIndex,
                    offsetBytes = it.offsetBytes,
                    lengthBytes = it.lengthBytes,
                    weakRollingHash = it.weakRollingHash,
                    strongSha256Hex = it.strongSha256
                )
            }
        )
    }
}

sealed class DeltaPatchOp {
    data class CopyBlock(val blockIndex: Int, val offsetBytes: Long, val lengthBytes: Int) : DeltaPatchOp()
    data class LiteralData(val bytes: ByteArray) : DeltaPatchOp() {
        override fun equals(other: Any?): Boolean =
            this === other || (other is LiteralData && bytes.contentEquals(other.bytes))
        override fun hashCode(): Int = bytes.contentHashCode()
    }
}

@Keep
data class DeltaPatch(
    val relativePath: String,
    val baseFileSha256Hex: String,
    val targetFileSha256Hex: String,
    val baseRevisionId: String,
    val targetRevisionId: String,
    val blockSizeBytes: Int,
    val targetTotalBytes: Long,
    val operations: List<DeltaPatchOp>,
    val savedBytes: Long,
    val literalBytes: Long
) {
    fun toWirePayload(syncRootId: String): DeltaPatchPayload = DeltaPatchPayload(
        syncRootId = syncRootId,
        relativePath = relativePath,
        baseFileSha256 = baseFileSha256Hex,
        targetFileSha256 = targetFileSha256Hex,
        baseRevisionId = baseRevisionId,
        targetRevisionId = targetRevisionId,
        blockSizeBytes = blockSizeBytes,
        targetTotalBytes = targetTotalBytes,
        operations = operations.map { op ->
            when (op) {
                is DeltaPatchOp.CopyBlock -> DeltaPatchWireOp(
                    kind = "copy",
                    blockIndex = op.blockIndex,
                    offsetBytes = op.offsetBytes,
                    lengthBytes = op.lengthBytes,
                    dataBase64 = null
                )
                is DeltaPatchOp.LiteralData -> DeltaPatchWireOp(
                    kind = "literal",
                    blockIndex = null,
                    offsetBytes = null,
                    lengthBytes = op.bytes.size,
                    dataBase64 = Base64.encodeToString(op.bytes, Base64.NO_WRAP)
                )
            }
        },
        savedBytes = savedBytes,
        literalBytes = literalBytes
    )

    companion object {
        fun fromWirePayload(payload: DeltaPatchPayload): DeltaPatch {
            val ops = payload.operations.map { item ->
                when {
                    item.kind == "copy" && item.blockIndex != null && item.offsetBytes != null -> {
                        DeltaPatchOp.CopyBlock(
                            blockIndex = item.blockIndex,
                            offsetBytes = item.offsetBytes,
                            lengthBytes = item.lengthBytes
                        )
                    }
                    item.kind == "literal" && item.dataBase64 != null -> {
                        val decoded = runCatching { Base64.decode(item.dataBase64, Base64.DEFAULT) }.getOrNull()
                            ?: throw DeltaSyncException("Invalid base64 literal in delta patch")
                        DeltaPatchOp.LiteralData(decoded)
                    }
                    else -> throw DeltaSyncException("Malformed delta patch operation: ${item.kind}")
                }
            }
            return DeltaPatch(
                relativePath = payload.relativePath,
                baseFileSha256Hex = payload.baseFileSha256,
                targetFileSha256Hex = payload.targetFileSha256,
                baseRevisionId = payload.baseRevisionId,
                targetRevisionId = payload.targetRevisionId,
                blockSizeBytes = payload.blockSizeBytes,
                targetTotalBytes = payload.targetTotalBytes,
                operations = ops,
                savedBytes = payload.savedBytes,
                literalBytes = payload.literalBytes
            )
        }
    }
}

enum class DeltaSyncResolution(val wireValue: String) {
    IDENTICAL("identical"),
    FAST_FORWARD_LOCAL("fastForwardLocal"),
    FAST_FORWARD_REMOTE("fastForwardRemote"),
    CONFLICT("conflict")
}

@Keep
data class DeltaConflictReport(
    val relativePath: String,
    val commonAncestorSha256: String?,
    val localSha256: String,
    val remoteSha256: String,
    val localModifiedMs: Long,
    val remoteModifiedMs: Long,
    val localDeviceId: String,
    val remoteDeviceId: String,
    val resolution: DeltaSyncResolution,
    val conflictCopyPath: String?
) {
    fun toWirePayload(syncRootId: String): DeltaConflictPayload = DeltaConflictPayload(
        syncRootId = syncRootId,
        relativePath = relativePath,
        commonAncestorSha256 = commonAncestorSha256,
        localSha256 = localSha256,
        remoteSha256 = remoteSha256,
        localModifiedMs = localModifiedMs,
        remoteModifiedMs = remoteModifiedMs,
        localDeviceId = localDeviceId,
        remoteDeviceId = remoteDeviceId,
        resolution = resolution.wireValue,
        conflictCopyPath = conflictCopyPath
    )
}

/**
 * `[FEAT-21]` Byte-compatible Kotlin mirror of `DroidLinkCore/Sync/DeltaSyncEngine.swift`.
 * Implements Adler-32 rolling weak checksums + SHA-256 strong block verification,
 * O(N) delta patching, and deterministic 3-way conflict detection.
 */
object DeltaSyncEngine {
    const val MIN_BLOCK_SIZE: Int = 64
    const val DEFAULT_BLOCK_SIZE: Int = 4096
    const val MAX_BLOCK_SIZE: Int = 262_144
    private const val ADLER_MOD: Long = 65_521L

    fun rollingHash(bytes: ByteArray, start: Int = 0, end: Int = bytes.size): Long {
        var a = 1L
        var b = 0L
        for (i in start until end) {
            val unsigned = bytes[i].toInt() and 0xFF
            a = (a + unsigned) % ADLER_MOD
            b = (b + a) % ADLER_MOD
        }
        return ((b shl 16) or a) and 0xFFFFFFFFL
    }

    fun rollHash(previousHash: Long, outByte: Byte, inByte: Byte, windowSize: Int): Long {
        val aOld = previousHash and 0xFFFFL
        val bOld = (previousHash ushr 16) and 0xFFFFL
        val outVal = (outByte.toInt() and 0xFF).toLong()
        val inVal = (inByte.toInt() and 0xFF).toLong()
        val len = windowSize.toLong()

        var aNew = (aOld - outVal + inVal) % ADLER_MOD
        if (aNew < 0) aNew += ADLER_MOD

        val removedContribution = (len * outVal) % ADLER_MOD
        var bNew = (bOld - removedContribution + aNew - 1L) % ADLER_MOD
        if (bNew < 0) bNew += ADLER_MOD

        return ((bNew shl 16) or aNew) and 0xFFFFFFFFL
    }

    fun computeSignature(
        data: ByteArray,
        relativePath: String,
        blockSize: Int = DEFAULT_BLOCK_SIZE,
        modifiedMs: Long = 0L,
        revisionId: String = ""
    ): DeltaFileSignature {
        if (blockSize < MIN_BLOCK_SIZE || blockSize > MAX_BLOCK_SIZE) {
            throw DeltaSyncException("Invalid block size: $blockSize")
        }
        val fileSha256 = sha256Hex(data)
        val blocks = mutableListOf<DeltaBlockSignature>()
        var offset = 0
        var blockIndex = 0
        while (offset < data.size) {
            val end = minOf(data.size, offset + blockSize)
            val weak = rollingHash(data, offset, end)
            val strong = sha256Hex(data, offset, end - offset)
            blocks.add(
                DeltaBlockSignature(
                    blockIndex = blockIndex,
                    offsetBytes = offset.toLong(),
                    lengthBytes = end - offset,
                    weakRollingHash = weak,
                    strongSha256Hex = strong
                )
            )
            offset = end
            blockIndex++
        }
        return DeltaFileSignature(
            relativePath = relativePath,
            blockSizeBytes = blockSize,
            totalBytes = data.size.toLong(),
            fileSha256Hex = fileSha256,
            modifiedMs = modifiedMs,
            revisionId = revisionId,
            blocks = blocks
        )
    }

    fun computePatch(
        baseSignature: DeltaFileSignature,
        targetData: ByteArray,
        targetRevisionId: String = ""
    ): DeltaPatch {
        val blockSize = maxOf(MIN_BLOCK_SIZE, baseSignature.blockSizeBytes)
        val targetSha256 = sha256Hex(targetData)

        val fullBuckets = HashMap<Long, MutableList<DeltaBlockSignature>>()
        var tailBlock: DeltaBlockSignature? = null
        for (block in baseSignature.blocks) {
            if (block.lengthBytes == blockSize) {
                fullBuckets.getOrPut(block.weakRollingHash) { mutableListOf() }.add(block)
            } else {
                tailBlock = block
            }
        }

        val ops = mutableListOf<DeltaPatchOp>()
        val literalBuffer = ByteArrayOutputStream()
        var savedBytes = 0L
        var literalBytes = 0L

        fun flushLiterals() {
            if (literalBuffer.size() > 0) {
                val arr = literalBuffer.toByteArray()
                literalBytes += arr.size.toLong()
                ops.add(DeltaPatchOp.LiteralData(arr))
                literalBuffer.reset()
            }
        }

        var pos = 0
        var currentWeakHash: Long? = null

        while (pos + blockSize <= targetData.size) {
            val weak = currentWeakHash ?: rollingHash(targetData, pos, pos + blockSize).also {
                currentWeakHash = it
            }

            var matched: DeltaBlockSignature? = null
            val candidates = fullBuckets[weak]
            if (candidates != null) {
                val strong = sha256Hex(targetData, pos, blockSize)
                matched = candidates.firstOrNull { it.strongSha256Hex.equals(strong, ignoreCase = true) }
            }

            if (matched != null) {
                flushLiterals()
                ops.add(
                    DeltaPatchOp.CopyBlock(
                        blockIndex = matched.blockIndex,
                        offsetBytes = matched.offsetBytes,
                        lengthBytes = matched.lengthBytes
                    )
                )
                savedBytes += matched.lengthBytes.toLong()
                pos += blockSize
                currentWeakHash = null
            } else {
                val outgoing = targetData[pos]
                literalBuffer.write(outgoing.toInt() and 0xFF)
                pos++
                currentWeakHash = if (pos + blockSize <= targetData.size) {
                    val incoming = targetData[pos + blockSize - 1]
                    rollHash(weak, outgoing, incoming, blockSize)
                } else {
                    null
                }
            }
        }

        if (pos < targetData.size) {
            val remainingLen = targetData.size - pos
            val tail = tailBlock
            if (tail != null &&
                tail.lengthBytes == remainingLen &&
                rollingHash(targetData, pos, targetData.size) == tail.weakRollingHash &&
                sha256Hex(targetData, pos, remainingLen).equals(tail.strongSha256Hex, ignoreCase = true)
            ) {
                flushLiterals()
                ops.add(
                    DeltaPatchOp.CopyBlock(
                        blockIndex = tail.blockIndex,
                        offsetBytes = tail.offsetBytes,
                        lengthBytes = tail.lengthBytes
                    )
                )
                savedBytes += tail.lengthBytes.toLong()
            } else {
                literalBuffer.write(targetData, pos, remainingLen)
            }
        }

        flushLiterals()

        return DeltaPatch(
            relativePath = baseSignature.relativePath,
            baseFileSha256Hex = baseSignature.fileSha256Hex,
            targetFileSha256Hex = targetSha256,
            baseRevisionId = baseSignature.revisionId,
            targetRevisionId = targetRevisionId,
            blockSizeBytes = blockSize,
            targetTotalBytes = targetData.size.toLong(),
            operations = ops,
            savedBytes = savedBytes,
            literalBytes = literalBytes
        )
    }

    fun applyPatch(patch: DeltaPatch, baseData: ByteArray): ByteArray {
        val actualBaseSha = sha256Hex(baseData)
        val expectedBaseSha = normalizeHex(patch.baseFileSha256Hex)
        if (!constantTimeEquals(actualBaseSha, expectedBaseSha)) {
            throw DeltaSyncException("Base checksum mismatch: expected=$expectedBaseSha actual=$actualBaseSha")
        }

        val out = ByteArrayOutputStream(patch.targetTotalBytes.coerceIn(0L, Int.MAX_VALUE.toLong()).toInt())
        for (op in patch.operations) {
            when (op) {
                is DeltaPatchOp.CopyBlock -> {
                    val start = op.offsetBytes.toInt()
                    val end = start + op.lengthBytes
                    if (op.offsetBytes < 0 || op.lengthBytes < 0 || end > baseData.size) {
                        throw DeltaSyncException("Invalid copy range offset=${op.offsetBytes} len=${op.lengthBytes}")
                    }
                    out.write(baseData, start, op.lengthBytes)
                }
                is DeltaPatchOp.LiteralData -> {
                    out.write(op.bytes)
                }
            }
        }

        val reconstructed = out.toByteArray()
        val actualTargetSha = sha256Hex(reconstructed)
        val expectedTargetSha = normalizeHex(patch.targetFileSha256Hex)
        if (!constantTimeEquals(actualTargetSha, expectedTargetSha)) {
            throw DeltaSyncException("Target checksum mismatch: expected=$expectedTargetSha actual=$actualTargetSha")
        }
        return reconstructed
    }

    fun detectConflict(
        relativePath: String,
        commonAncestorSha256: String?,
        localSha256: String,
        remoteSha256: String,
        localModifiedMs: Long,
        remoteModifiedMs: Long,
        localDeviceId: String,
        remoteDeviceId: String
    ): DeltaConflictReport {
        val normLocal = normalizeHex(localSha256)
        val normRemote = normalizeHex(remoteSha256)
        val normAncestor = commonAncestorSha256?.let { normalizeHex(it) }

        if (normLocal == normRemote) {
            return DeltaConflictReport(
                relativePath = relativePath,
                commonAncestorSha256 = normAncestor,
                localSha256 = normLocal,
                remoteSha256 = normRemote,
                localModifiedMs = localModifiedMs,
                remoteModifiedMs = remoteModifiedMs,
                localDeviceId = localDeviceId,
                remoteDeviceId = remoteDeviceId,
                resolution = DeltaSyncResolution.IDENTICAL,
                conflictCopyPath = null
            )
        }

        if (normAncestor != null && normLocal == normAncestor) {
            return DeltaConflictReport(
                relativePath = relativePath,
                commonAncestorSha256 = normAncestor,
                localSha256 = normLocal,
                remoteSha256 = normRemote,
                localModifiedMs = localModifiedMs,
                remoteModifiedMs = remoteModifiedMs,
                localDeviceId = localDeviceId,
                remoteDeviceId = remoteDeviceId,
                resolution = DeltaSyncResolution.FAST_FORWARD_LOCAL,
                conflictCopyPath = null
            )
        }

        if (normAncestor != null && normRemote == normAncestor) {
            return DeltaConflictReport(
                relativePath = relativePath,
                commonAncestorSha256 = normAncestor,
                localSha256 = normLocal,
                remoteSha256 = normRemote,
                localModifiedMs = localModifiedMs,
                remoteModifiedMs = remoteModifiedMs,
                localDeviceId = localDeviceId,
                remoteDeviceId = remoteDeviceId,
                resolution = DeltaSyncResolution.FAST_FORWARD_REMOTE,
                conflictCopyPath = null
            )
        }

        return DeltaConflictReport(
            relativePath = relativePath,
            commonAncestorSha256 = normAncestor,
            localSha256 = normLocal,
            remoteSha256 = normRemote,
            localModifiedMs = localModifiedMs,
            remoteModifiedMs = remoteModifiedMs,
            localDeviceId = localDeviceId,
            remoteDeviceId = remoteDeviceId,
            resolution = DeltaSyncResolution.CONFLICT,
            conflictCopyPath = buildConflictCopyPath(relativePath, remoteDeviceId, remoteModifiedMs)
        )
    }

    fun buildConflictCopyPath(
        relativePath: String,
        remoteDeviceId: String,
        remoteModifiedMs: Long
    ): String {
        val safeDevice = remoteDeviceId.filter { it.isLetterOrDigit() || it == '-' || it == '_' }.take(24)
        val deviceTag = safeDevice.ifEmpty { "peer" }
        val normalized = relativePath.replace('\\', '/')
        val slashIdx = normalized.lastIndexOf('/')
        val dir = if (slashIdx >= 0) normalized.substring(0, slashIdx) else ""
        val fileName = if (slashIdx >= 0) normalized.substring(slashIdx + 1) else normalized
        if (fileName.isEmpty()) {
            return "$normalized.conflict-$deviceTag-$remoteModifiedMs"
        }
        val suffix = ".conflict-$deviceTag-$remoteModifiedMs"
        val dotIdx = fileName.lastIndexOf('.')
        val conflictFileName = if (dotIdx > 0) {
            "${fileName.substring(0, dotIdx)}$suffix${fileName.substring(dotIdx)}"
        } else {
            "$fileName$suffix"
        }
        return if (dir.isEmpty()) conflictFileName else "$dir/$conflictFileName"
    }

    fun sha256Hex(data: ByteArray, offset: Int = 0, length: Int = data.size): String {
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update(data, offset, length)
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun normalizeHex(raw: String): String =
        raw.trim().replace(":", "").lowercase(Locale.ROOT)

    private fun constantTimeEquals(a: String, b: String): Boolean =
        MessageDigest.isEqual(a.toByteArray(StandardCharsets.UTF_8), b.toByteArray(StandardCharsets.UTF_8))
}
