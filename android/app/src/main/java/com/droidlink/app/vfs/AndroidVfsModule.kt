// Built with DroidLink by Vaibhav Tripathi.
package com.droidlink.app.vfs

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.ThumbnailUtils
import android.os.Environment
import android.util.Base64
import android.util.Size
import android.webkit.MimeTypeMap
import com.droidlink.app.protocol.DroidLinkFeatureModule
import com.droidlink.app.protocol.DroidLinkTransportRouter
import com.droidlink.app.protocol.FsDeletePayload
import com.droidlink.app.protocol.FsListPayload
import com.droidlink.app.protocol.FsListResponsePayload
import com.droidlink.app.protocol.FsMkdirPayload
import com.droidlink.app.protocol.FsOpResultPayload
import com.droidlink.app.protocol.FsRangePullPayload
import com.droidlink.app.protocol.FsRangePullResponsePayload
import com.droidlink.app.protocol.FsRangePushAckPayload
import com.droidlink.app.protocol.FsRangePushPayload
import com.droidlink.app.protocol.FsRenamePayload
import com.droidlink.app.protocol.FsStatPayload
import com.droidlink.app.protocol.FsStatResponsePayload
import com.droidlink.app.protocol.FsThumbnailPayload
import com.droidlink.app.protocol.FsThumbnailResponsePayload
import com.droidlink.app.protocol.MessageTypes
import com.droidlink.app.protocol.ProtocolCodec
import com.droidlink.app.protocol.RawWireEnvelope
import com.droidlink.app.protocol.VfsEntryItem
import com.droidlink.app.security.RemoteFileBiometricGate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.util.Locale

/**
 * `[FEAT-1]` Canonical path-traversal, symlink-escape, and system-partition guard for
 * Android's Zero-ADB mTLS Virtual File System.
 *
 * Strictly confines every VFS request inside the configured shared storage / SAF root(s).
 */
class VfsPathGuard(
    roots: List<File>
) {
    private val canonicalRoots: List<File> = roots
        .mapNotNull { runCatching { it.canonicalFile }.getOrNull() }
        .distinctBy { it.path }

    val primaryRoot: File
        get() = canonicalRoots.firstOrNull()
            ?: throw IllegalStateException("No VFS root directories configured")

    /**
     * Resolves a virtual path (e.g. `"/"`, `"/DCIM/Camera"`, `"/sdcard/Download/a.pdf"`)
     * to a canonical `File` strictly inside one of [canonicalRoots].
     *
     * Rejects `..`, null bytes, Windows drive paths, system directories (`/data`, `/system`, `/proc`),
     * and symlinks whose canonical target escapes the allowed root boundary.
     */
    fun resolve(rawPath: String): Result<File> {
        if (canonicalRoots.isEmpty()) {
            return Result.failure(SecurityException("No allowed VFS storage roots configured"))
        }

        val normalized = normalizeRequestedPath(rawPath)
            ?: return Result.failure(SecurityException("Path rejected by VFS traversal guard: $rawPath"))

        if (isForbiddenSystemPath(normalized)) {
            return Result.failure(SecurityException("Access to system path denied: $rawPath"))
        }

        val root = primaryRoot
        val stripped = stripSharedStoragePrefix(normalized)
        val candidate = if (stripped.isEmpty()) root else File(root, stripped)

        val resolved = runCatching { resolveCanonicalSafely(candidate) }.getOrElse { err ->
            return Result.failure(SecurityException("Unable to canonicalize path: ${err.message}"))
        }

        val insideAllowedRoot = canonicalRoots.any { allowed ->
            isInsideRoot(resolved, allowed)
        }
        if (!insideAllowedRoot) {
            return Result.failure(SecurityException("Resolved path escapes allowed VFS root: $rawPath"))
        }

        return Result.success(resolved)
    }

    /**
     * Converts a file inside [primaryRoot] back to a clean virtual VFS path starting with `"/"`.
     */
    fun toVirtualPath(file: File): String {
        val canonical = runCatching { file.canonicalFile }.getOrDefault(file)
        val rootPath = primaryRoot.path
        if (canonical.path == rootPath) return "/"
        val prefix = if (rootPath.endsWith(File.separator)) rootPath else "$rootPath${File.separator}"
        if (canonical.path.startsWith(prefix)) {
            val rel = canonical.path.removePrefix(prefix).replace(File.separatorChar, '/')
            return "/$rel"
        }
        return "/${canonical.name}"
    }

    fun isRootDirectory(file: File): Boolean {
        val canonical = runCatching { file.canonicalFile }.getOrDefault(file)
        return canonicalRoots.any { it.path == canonical.path }
    }

    private fun resolveCanonicalSafely(candidate: File): File {
        if (candidate.exists()) {
            return candidate.canonicalFile
        }
        // For files/directories not yet created (mkdir / rename destination / push),
        // walk up to the nearest existing ancestor, canonicalize it, and append remaining segments.
        val trailingSegments = ArrayDeque<String>()
        var cursor: File? = candidate
        while (cursor != null && !cursor.exists()) {
            trailingSegments.addFirst(cursor.name)
            cursor = cursor.parentFile
        }
        val base = cursor?.canonicalFile
            ?: throw SecurityException("No valid ancestor directory")
        var current = base
        for (segment in trailingSegments) {
            if (segment.isEmpty() || segment == "." || segment == "..") {
                throw SecurityException("Illegal path segment: $segment")
            }
            current = File(current, segment)
        }
        return current
    }

    private fun isInsideRoot(target: File, root: File): Boolean {
        val targetPath = target.path
        val rootPath = root.path
        if (targetPath == rootPath) return true
        val requiredPrefix = if (rootPath.endsWith(File.separator)) rootPath else "$rootPath${File.separator}"
        return targetPath.startsWith(requiredPrefix)
    }

    companion object {
        private val FORBIDDEN_PREFIXES = listOf(
            "/data",
            "/system",
            "/proc",
            "/etc",
            "/dev",
            "/sys",
            "/vendor",
            "/apex",
            "/root",
            "/mnt/runtime",
            "/oem",
            "/product"
        )

        private val SHARED_STORAGE_ALIASES = listOf(
            "/storage/emulated/0",
            "/sdcard",
            "/mnt/sdcard"
        )

        fun normalizeRequestedPath(rawPath: String): String? {
            if (rawPath.contains('\u0000') || rawPath.contains('\r') || rawPath.contains('\n')) {
                return null
            }
            val replaced = rawPath.trim().replace('\\', '/')
            if (replaced.isEmpty() || replaced == "/" || replaced == ".") {
                return "/"
            }
            if (replaced.startsWith("~") || Regex("^[A-Za-z]:").containsMatchIn(replaced)) {
                return null
            }
            // Reject encoded traversal attempts or raw dot-dot segments before resolution.
            val lower = replaced.lowercase(Locale.ROOT)
            if (lower.contains("%2e%2e") || lower.contains("%2f") || lower.contains("%5c")) {
                return null
            }

            val segments = replaced.split('/').filter { it.isNotEmpty() }
            for (seg in segments) {
                if (seg == ".." || seg == ".") return null
                if (seg.any { it.code < 0x20 }) return null
            }
            return "/" + segments.joinToString("/")
        }

        private fun isForbiddenSystemPath(normalized: String): Boolean {
            val lower = normalized.lowercase(Locale.ROOT)
            return FORBIDDEN_PREFIXES.any { prefix ->
                lower == prefix || lower.startsWith("$prefix/")
            }
        }

        private fun stripSharedStoragePrefix(normalized: String): String {
            for (alias in SHARED_STORAGE_ALIASES) {
                if (normalized.equals(alias, ignoreCase = true)) {
                    return ""
                }
                if (normalized.startsWith("$alias/", ignoreCase = true)) {
                    return normalized.substring(alias.length + 1)
                }
            }
            return normalized.trimStart('/')
        }
    }
}

/**
 * `[FEAT-1]` Zero-ADB Wireless Android Virtual File System handler over mTLS 1.3.
 *
 * Supports `fs_list`, `fs_stat`, `fs_thumbnail`, `fs_mkdir`, `fs_rename`, `fs_delete`,
 * `fs_range_pull`, and `fs_range_push` strictly scoped to shared storage / SAF roots
 * with canonical path-traversal guards and optional `[FEAT-18]` Biometric approval gate.
 */
class AndroidVfsModule(
    context: Context,
    private val router: DroidLinkTransportRouter,
    private val pathGuard: VfsPathGuard = defaultPathGuard(context),
    private val biometricGate: RemoteFileBiometricGate? = null
) : DroidLinkFeatureModule {

    private val appContext = context.applicationContext

    override val handledTypes: Set<String> = setOf(
        MessageTypes.FS_LIST,
        MessageTypes.FS_STAT,
        MessageTypes.FS_THUMBNAIL,
        MessageTypes.FS_MKDIR,
        MessageTypes.FS_RENAME,
        MessageTypes.FS_DELETE,
        MessageTypes.FS_RANGE_PULL,
        MessageTypes.FS_RANGE_PUSH
    )

    override suspend fun handle(envelope: RawWireEnvelope) {
        val peerId = envelope.deviceId
        when (envelope.type) {
            MessageTypes.FS_LIST -> {
                val req = ProtocolCodec.decodePayload(envelope, FsListPayload.serializer())
                val response = handleList(req, peerId)
                router.send(MessageTypes.FS_LIST_RESPONSE, response, FsListResponsePayload.serializer(), peerId)
            }

            MessageTypes.FS_STAT -> {
                val req = ProtocolCodec.decodePayload(envelope, FsStatPayload.serializer())
                val response = handleStat(req, peerId)
                router.send(MessageTypes.FS_STAT_RESPONSE, response, FsStatResponsePayload.serializer(), peerId)
            }

            MessageTypes.FS_THUMBNAIL -> {
                val req = ProtocolCodec.decodePayload(envelope, FsThumbnailPayload.serializer())
                val response = handleThumbnail(req, peerId)
                router.send(MessageTypes.FS_THUMBNAIL_RESPONSE, response, FsThumbnailResponsePayload.serializer(), peerId)
            }

            MessageTypes.FS_MKDIR -> {
                val req = ProtocolCodec.decodePayload(envelope, FsMkdirPayload.serializer())
                val response = handleMkdir(req, peerId)
                router.send(MessageTypes.FS_OP_RESULT, response, FsOpResultPayload.serializer(), peerId)
            }

            MessageTypes.FS_RENAME -> {
                val req = ProtocolCodec.decodePayload(envelope, FsRenamePayload.serializer())
                val response = handleRename(req, peerId)
                router.send(MessageTypes.FS_OP_RESULT, response, FsOpResultPayload.serializer(), peerId)
            }

            MessageTypes.FS_DELETE -> {
                val req = ProtocolCodec.decodePayload(envelope, FsDeletePayload.serializer())
                val response = handleDelete(req, peerId)
                router.send(MessageTypes.FS_OP_RESULT, response, FsOpResultPayload.serializer(), peerId)
            }

            MessageTypes.FS_RANGE_PULL -> {
                val req = ProtocolCodec.decodePayload(envelope, FsRangePullPayload.serializer())
                val response = handleRangePull(req, peerId)
                router.send(MessageTypes.FS_RANGE_PULL_RESPONSE, response, FsRangePullResponsePayload.serializer(), peerId)
            }

            MessageTypes.FS_RANGE_PUSH -> {
                val req = ProtocolCodec.decodePayload(envelope, FsRangePushPayload.serializer())
                val response = handleRangePush(req, peerId)
                router.send(MessageTypes.FS_RANGE_PUSH_ACK, response, FsRangePushAckPayload.serializer(), peerId)
            }
        }
    }

    private fun checkBiometricAccess(peerDeviceId: String): String? {
        val gate = biometricGate ?: return null
        return if (gate.isAccessAuthorized(peerDeviceId)) {
            null
        } else {
            BIOMETRIC_REQUIRED_ERROR
        }
    }

    suspend fun handleList(req: FsListPayload, peerDeviceId: String): FsListResponsePayload = withContext(Dispatchers.IO) {
        checkBiometricAccess(peerDeviceId)?.let { err ->
            return@withContext FsListResponsePayload(
                requestId = req.requestId,
                path = req.path,
                entries = emptyList(),
                errorMessage = err
            )
        }

        val dir = pathGuard.resolve(req.path).getOrElse { err ->
            return@withContext FsListResponsePayload(
                requestId = req.requestId,
                path = req.path,
                entries = emptyList(),
                errorMessage = err.message ?: "Access denied"
            )
        }

        if (!dir.exists() || !dir.isDirectory) {
            return@withContext FsListResponsePayload(
                requestId = req.requestId,
                path = req.path,
                entries = emptyList(),
                errorMessage = "Directory not found"
            )
        }

        val allChildren = (dir.listFiles()?.toList() ?: emptyList())
            .filter { req.includeHidden || !it.name.startsWith(".") }
            .sortedWith(compareBy<File>({ !it.isDirectory }, { it.name.lowercase(Locale.ROOT) }))

        val offset = req.cursor?.toIntOrNull()?.coerceAtLeast(0) ?: 0
        val limit = req.limit.coerceIn(1, MAX_LIST_LIMIT)
        val page = allChildren.drop(offset).take(limit)
        val nextCursor = if (offset + page.size < allChildren.size) {
            (offset + page.size).toString()
        } else {
            null
        }

        FsListResponsePayload(
            requestId = req.requestId,
            path = pathGuard.toVirtualPath(dir),
            entries = page.map { toVfsEntry(it, computeSha256 = false) },
            nextCursor = nextCursor
        )
    }

    suspend fun handleStat(req: FsStatPayload, peerDeviceId: String): FsStatResponsePayload = withContext(Dispatchers.IO) {
        checkBiometricAccess(peerDeviceId)?.let { err ->
            return@withContext FsStatResponsePayload(requestId = req.requestId, exists = false, errorMessage = err)
        }
        val file = pathGuard.resolve(req.path).getOrElse { err ->
            return@withContext FsStatResponsePayload(
                requestId = req.requestId,
                exists = false,
                errorMessage = err.message ?: "Access denied"
            )
        }
        if (!file.exists()) {
            return@withContext FsStatResponsePayload(requestId = req.requestId, exists = false)
        }
        FsStatResponsePayload(
            requestId = req.requestId,
            exists = true,
            entry = toVfsEntry(file, computeSha256 = req.computeSha256 && file.isFile)
        )
    }

    suspend fun handleThumbnail(req: FsThumbnailPayload, peerDeviceId: String): FsThumbnailResponsePayload = withContext(Dispatchers.IO) {
        checkBiometricAccess(peerDeviceId)?.let { err ->
            return@withContext FsThumbnailResponsePayload(
                requestId = req.requestId,
                path = req.path,
                errorMessage = err
            )
        }
        val file = pathGuard.resolve(req.path).getOrElse { err ->
            return@withContext FsThumbnailResponsePayload(
                requestId = req.requestId,
                path = req.path,
                errorMessage = err.message ?: "Access denied"
            )
        }
        if (!file.exists() || !file.isFile) {
            return@withContext FsThumbnailResponsePayload(
                requestId = req.requestId,
                path = req.path,
                errorMessage = "File not found"
            )
        }

        val maxW = req.maxWidth.coerceIn(32, 1024)
        val maxH = req.maxHeight.coerceIn(32, 1024)
        val quality = req.quality.coerceIn(30, 95)
        val mime = guessMimeType(file.name)

        val bitmap: Bitmap? = runCatching {
            when {
                mime.startsWith("video/") -> {
                    ThumbnailUtils.createVideoThumbnail(file, Size(maxW, maxH), null)
                }
                mime.startsWith("image/") -> {
                    decodeScaledBitmap(file, maxW, maxH)
                }
                else -> null
            }
        }.getOrNull()

        if (bitmap == null) {
            return@withContext FsThumbnailResponsePayload(
                requestId = req.requestId,
                path = pathGuard.toVirtualPath(file),
                errorMessage = "Thumbnail unavailable for $mime"
            )
        }

        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
        val w = bitmap.width
        val h = bitmap.height
        bitmap.recycle()

        FsThumbnailResponsePayload(
            requestId = req.requestId,
            path = pathGuard.toVirtualPath(file),
            mimeType = "image/jpeg",
            width = w,
            height = h,
            thumbnailBase64 = Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
        )
    }

    suspend fun handleMkdir(req: FsMkdirPayload, peerDeviceId: String): FsOpResultPayload = withContext(Dispatchers.IO) {
        checkBiometricAccess(peerDeviceId)?.let { err ->
            return@withContext FsOpResultPayload(req.requestId, "mkdir", false, errorMessage = err)
        }
        val dir = pathGuard.resolve(req.path).getOrElse { err ->
            return@withContext FsOpResultPayload(req.requestId, "mkdir", false, errorMessage = err.message)
        }
        val created = if (dir.exists()) {
            dir.isDirectory
        } else if (req.createIntermediates) {
            dir.mkdirs()
        } else {
            dir.mkdir()
        }
        FsOpResultPayload(
            requestId = req.requestId,
            operation = "mkdir",
            success = created,
            resultingPath = if (created) pathGuard.toVirtualPath(dir) else null,
            errorMessage = if (created) null else "Failed to create directory"
        )
    }

    suspend fun handleRename(req: FsRenamePayload, peerDeviceId: String): FsOpResultPayload = withContext(Dispatchers.IO) {
        checkBiometricAccess(peerDeviceId)?.let { err ->
            return@withContext FsOpResultPayload(req.requestId, "rename", false, errorMessage = err)
        }
        val source = pathGuard.resolve(req.sourcePath).getOrElse { err ->
            return@withContext FsOpResultPayload(req.requestId, "rename", false, errorMessage = err.message)
        }
        val dest = pathGuard.resolve(req.destinationPath).getOrElse { err ->
            return@withContext FsOpResultPayload(req.requestId, "rename", false, errorMessage = err.message)
        }
        if (pathGuard.isRootDirectory(source)) {
            return@withContext FsOpResultPayload(req.requestId, "rename", false, errorMessage = "Cannot rename storage root")
        }
        if (!source.exists()) {
            return@withContext FsOpResultPayload(req.requestId, "rename", false, errorMessage = "Source path not found")
        }
        if (dest.exists() && !req.overwrite) {
            return@withContext FsOpResultPayload(req.requestId, "rename", false, errorMessage = "Destination already exists")
        }

        dest.parentFile?.mkdirs()
        if (dest.exists() && req.overwrite) {
            dest.deleteRecursively()
        }
        val moved = source.renameTo(dest) || runCatching {
            if (source.isFile) {
                source.copyTo(dest, overwrite = req.overwrite)
                source.delete()
            } else {
                source.copyRecursively(dest, overwrite = req.overwrite)
                source.deleteRecursively()
            }
        }.getOrDefault(false)

        FsOpResultPayload(
            requestId = req.requestId,
            operation = "rename",
            success = moved,
            resultingPath = if (moved) pathGuard.toVirtualPath(dest) else null,
            errorMessage = if (moved) null else "Rename operation failed"
        )
    }

    suspend fun handleDelete(req: FsDeletePayload, peerDeviceId: String): FsOpResultPayload = withContext(Dispatchers.IO) {
        checkBiometricAccess(peerDeviceId)?.let { err ->
            return@withContext FsOpResultPayload(req.requestId, "delete", false, errorMessage = err)
        }
        val target = pathGuard.resolve(req.path).getOrElse { err ->
            return@withContext FsOpResultPayload(req.requestId, "delete", false, errorMessage = err.message)
        }
        if (pathGuard.isRootDirectory(target)) {
            return@withContext FsOpResultPayload(req.requestId, "delete", false, errorMessage = "Cannot delete storage root")
        }
        if (!target.exists()) {
            return@withContext FsOpResultPayload(req.requestId, "delete", false, errorMessage = "Path not found")
        }
        if (target.isDirectory && !req.recursive && !target.list().isNullOrEmpty()) {
            return@withContext FsOpResultPayload(
                req.requestId,
                "delete",
                false,
                errorMessage = "Directory is not empty (pass recursive=true)"
            )
        }

        val deleted = if (req.moveToTrash) {
            val trashDir = File(pathGuard.primaryRoot, ".DroidLinkTrash").apply { mkdirs() }
            val trashedTarget = File(trashDir, "${System.currentTimeMillis()}_${target.name}")
            target.renameTo(trashedTarget) || if (req.recursive) target.deleteRecursively() else target.delete()
        } else {
            if (req.recursive) target.deleteRecursively() else target.delete()
        }

        FsOpResultPayload(
            requestId = req.requestId,
            operation = "delete",
            success = deleted,
            resultingPath = pathGuard.toVirtualPath(target),
            errorMessage = if (deleted) null else "Delete operation failed"
        )
    }

    suspend fun handleRangePull(req: FsRangePullPayload, peerDeviceId: String): FsRangePullResponsePayload = withContext(Dispatchers.IO) {
        checkBiometricAccess(peerDeviceId)?.let { err ->
            return@withContext FsRangePullResponsePayload(
                requestId = req.requestId,
                path = req.path,
                offsetBytes = req.offsetBytes,
                totalBytes = 0L,
                dataBase64 = "",
                chunkSha256 = "",
                eof = true,
                errorMessage = err
            )
        }
        val file = pathGuard.resolve(req.path).getOrElse { err ->
            return@withContext FsRangePullResponsePayload(
                requestId = req.requestId,
                path = req.path,
                offsetBytes = req.offsetBytes,
                totalBytes = 0L,
                dataBase64 = "",
                chunkSha256 = "",
                eof = true,
                errorMessage = err.message ?: "Access denied"
            )
        }
        if (!file.exists() || !file.isFile) {
            return@withContext FsRangePullResponsePayload(
                requestId = req.requestId,
                path = req.path,
                offsetBytes = req.offsetBytes,
                totalBytes = 0L,
                dataBase64 = "",
                chunkSha256 = "",
                eof = true,
                errorMessage = "File not found"
            )
        }

        val total = file.length()
        val safeOffset = req.offsetBytes.coerceIn(0L, total)
        val clampedLen = req.lengthBytes.coerceIn(0, MAX_RANGE_CHUNK_BYTES)
        val toRead = minOf(clampedLen.toLong(), total - safeOffset).toInt()
        val buffer = ByteArray(toRead)

        if (toRead > 0) {
            RandomAccessFile(file, "r").use { raf ->
                raf.seek(safeOffset)
                var readTotal = 0
                while (readTotal < toRead) {
                    val n = raf.read(buffer, readTotal, toRead - readTotal)
                    if (n <= 0) break
                    readTotal += n
                }
            }
        }

        val chunkSha = sha256Hex(buffer)
        val b64 = Base64.encodeToString(buffer, Base64.NO_WRAP)
        val eof = (safeOffset + buffer.size) >= total

        FsRangePullResponsePayload(
            requestId = req.requestId,
            path = pathGuard.toVirtualPath(file),
            offsetBytes = safeOffset,
            totalBytes = total,
            dataBase64 = b64,
            chunkSha256 = chunkSha,
            eof = eof
        )
    }

    suspend fun handleRangePush(req: FsRangePushPayload, peerDeviceId: String): FsRangePushAckPayload = withContext(Dispatchers.IO) {
        checkBiometricAccess(peerDeviceId)?.let { err ->
            return@withContext FsRangePushAckPayload(
                requestId = req.requestId,
                path = req.path,
                acceptedOffsetBytes = req.offsetBytes,
                bytesWritten = 0,
                success = false,
                errorMessage = err
            )
        }
        val file = pathGuard.resolve(req.path).getOrElse { err ->
            return@withContext FsRangePushAckPayload(
                requestId = req.requestId,
                path = req.path,
                acceptedOffsetBytes = req.offsetBytes,
                bytesWritten = 0,
                success = false,
                errorMessage = err.message ?: "Access denied"
            )
        }
        if (pathGuard.isRootDirectory(file) || file.isDirectory) {
            return@withContext FsRangePushAckPayload(
                requestId = req.requestId,
                path = req.path,
                acceptedOffsetBytes = req.offsetBytes,
                bytesWritten = 0,
                success = false,
                errorMessage = "Target path is a directory"
            )
        }
        if (req.offsetBytes < 0L) {
            return@withContext FsRangePushAckPayload(
                requestId = req.requestId,
                path = req.path,
                acceptedOffsetBytes = req.offsetBytes,
                bytesWritten = 0,
                success = false,
                errorMessage = "Negative offset rejected"
            )
        }

        val bytes = runCatching { Base64.decode(req.dataBase64, Base64.DEFAULT) }.getOrNull()
            ?: return@withContext FsRangePushAckPayload(
                requestId = req.requestId,
                path = req.path,
                acceptedOffsetBytes = req.offsetBytes,
                bytesWritten = 0,
                success = false,
                errorMessage = "Invalid base64 payload"
            )

        if (req.chunkSha256.isNotBlank()) {
            val actualSha = sha256Hex(bytes)
            if (!actualSha.equals(req.chunkSha256.trim(), ignoreCase = true)) {
                return@withContext FsRangePushAckPayload(
                    requestId = req.requestId,
                    path = req.path,
                    acceptedOffsetBytes = req.offsetBytes,
                    bytesWritten = 0,
                    success = false,
                    errorMessage = "Chunk SHA-256 verification failed"
                )
            }
        }

        file.parentFile?.mkdirs()
        RandomAccessFile(file, "rw").use { raf ->
            if (req.truncate && req.offsetBytes == 0L) {
                raf.setLength(0L)
            }
            raf.seek(req.offsetBytes)
            raf.write(bytes)
            if (req.commit && req.totalBytes >= 0L) {
                raf.setLength(req.totalBytes)
            }
        }

        val verifiedWholeSha = if (req.commit) sha256FileHex(file) else null
        FsRangePushAckPayload(
            requestId = req.requestId,
            path = pathGuard.toVirtualPath(file),
            acceptedOffsetBytes = req.offsetBytes,
            bytesWritten = bytes.size,
            verifiedSha256 = verifiedWholeSha,
            success = true
        )
    }

    private fun toVfsEntry(file: File, computeSha256: Boolean): VfsEntryItem = VfsEntryItem(
        name = file.name.ifEmpty { "/" },
        path = pathGuard.toVirtualPath(file),
        isDirectory = file.isDirectory,
        sizeBytes = if (file.isFile) file.length() else 0L,
        modifiedMs = file.lastModified(),
        mimeType = if (file.isDirectory) "inode/directory" else guessMimeType(file.name),
        isReadable = file.canRead(),
        isWritable = file.canWrite(),
        sha256 = if (computeSha256 && file.isFile) sha256FileHex(file) else null
    )

    private fun decodeScaledBitmap(file: File, maxW: Int, maxH: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        var inSampleSize = 1
        while ((bounds.outWidth / inSampleSize) > maxW * 2 || (bounds.outHeight / inSampleSize) > maxH * 2) {
            inSampleSize *= 2
        }
        val opts = BitmapFactory.Options().apply { this.inSampleSize = inSampleSize }
        val decoded = BitmapFactory.decodeFile(file.absolutePath, opts) ?: return null
        if (decoded.width <= maxW && decoded.height <= maxH) return decoded

        val scale = minOf(maxW.toFloat() / decoded.width, maxH.toFloat() / decoded.height)
        val scaledW = (decoded.width * scale).toInt().coerceAtLeast(1)
        val scaledH = (decoded.height * scale).toInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(decoded, scaledW, scaledH, true)
        if (scaled !== decoded) decoded.recycle()
        return scaled
    }

    private fun guessMimeType(fileName: String): String {
        val ext = fileName.substringAfterLast('.', "").lowercase(Locale.ROOT)
        if (ext.isEmpty()) return "application/octet-stream"
        return when (ext) {
            "jpg", "jpeg" -> "image/jpeg"
            "png" -> "image/png"
            "webp" -> "image/webp"
            "heic", "heif" -> "image/heic"
            "gif" -> "image/gif"
            "mp4", "m4v" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "mov" -> "video/quicktime"
            "apk" -> "application/vnd.android.package-archive"
            "pdf" -> "application/pdf"
            "txt", "md", "log" -> "text/plain"
            else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
        }
    }

    companion object {
        const val BIOMETRIC_REQUIRED_ERROR = "Biometric approval required on Android"
        const val MAX_LIST_LIMIT = 500
        const val MAX_RANGE_CHUNK_BYTES = 512 * 1024

        fun defaultPathGuard(context: Context): VfsPathGuard {
            val roots = mutableListOf<File>()
            runCatching { Environment.getExternalStorageDirectory() }
                .getOrNull()
                ?.takeIf { it.exists() }
                ?.let { roots.add(it) }
            context.applicationContext.getExternalFilesDir(null)?.let { roots.add(it) }
            if (roots.isEmpty()) {
                roots.add(context.applicationContext.filesDir)
            }
            return VfsPathGuard(roots)
        }

        fun sha256Hex(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        fun sha256FileHex(file: File): String = runCatching {
            val digest = MessageDigest.getInstance("SHA-256")
            val buf = ByteArray(65_536)
            FileInputStream(file).use { input ->
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    digest.update(buf, 0, n)
                }
            }
            digest.digest().joinToString("") { "%02x".format(it) }
        }.getOrDefault("")
    }
}
