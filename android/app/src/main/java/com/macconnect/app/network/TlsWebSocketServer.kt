package com.macconnect.app.network

import android.os.Process
import com.macconnect.app.protocol.InputGuard
import com.macconnect.app.protocol.WireProtocol
import com.macconnect.app.security.IdentityStore
import com.macconnect.app.security.SessionCipher
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.cert.X509Certificate
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

class TlsWebSocketServer(
    private val identityStore: IdentityStore,
    private val preferredPort: Int = WireProtocol.DEFAULT_CONTROL_PORT,
    private val listener: Listener,
    private val isHostAllowedPolicy: ((String) -> Boolean)? = null
) {
    interface Listener {
        fun onServerListening(actualPort: Int)
        fun onClientConnected(session: ClientSession)
        fun onClientMessage(session: ClientSession, text: String)
        fun onClientDisconnected(session: ClientSession)
    }

    class ClientSession(
        val sessionId: String,
        val peerCertFingerprint: String,
        val remoteIp: String,
        val isUsbLoopback: Boolean,
        private val socket: SSLSocket,
        private val output: OutputStream,
        val peerCertDerBase64: String? = null
    ) {
        private val writeLock = Any()
        @Volatile var isOpen: Boolean = true

        fun sendText(text: String): Boolean {
            if (!isOpen) return false
            val payload = text.toByteArray(StandardCharsets.UTF_8)
            if (payload.size > WireProtocol.MAX_CONTROL_FRAME_BYTES) return false
            return sendFrame(opcode = 0x01, payload = payload)
        }

        fun sendPong(payload: ByteArray = ByteArray(0)): Boolean {
            if (payload.size > 125) return false
            return sendFrame(opcode = 0x0A, payload = payload)
        }

        private fun sendFrame(opcode: Int, payload: ByteArray): Boolean {
            synchronized(writeLock) {
                return try {
                    val header = ByteArrayOutputStream(10)
                    header.write(0x80 or (opcode and 0x0F))
                    when {
                        payload.size <= 125 -> header.write(payload.size)
                        payload.size <= 65535 -> {
                            header.write(126)
                            header.write((payload.size ushr 8) and 0xFF)
                            header.write(payload.size and 0xFF)
                        }
                        else -> {
                            header.write(127)
                            val len = payload.size.toLong()
                            for (shift in 56 downTo 0 step 8) {
                                header.write(((len ushr shift) and 0xFFL).toInt())
                            }
                        }
                    }
                    output.write(header.toByteArray())
                    output.write(payload)
                    output.flush()
                    true
                } catch (_: Exception) {
                    close()
                    false
                }
            }
        }

        fun close() {
            if (!isOpen) return
            isOpen = false
            try { socket.close() } catch (_: Exception) {}
        }
    }

    private val backgroundFactory = ThreadFactory { runnable ->
        Thread({
            try { Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND) } catch (_: Throwable) {}
            runnable.run()
        }, "mc-ws-listener").apply { isDaemon = true }
    }

    private val executor = Executors.newCachedThreadPool(backgroundFactory)
    private val clients = ConcurrentHashMap<String, ClientSession>()
    @Volatile private var serverSocket: SSLServerSocket? = null
    @Volatile var boundPort: Int = preferredPort
        private set

    fun start() {
        if (serverSocket != null) return
        val (sslCtx, _) = identityStore.createSslContext(requireAlreadyTrusted = false)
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
        listener.onServerListening(boundPort)

        executor.execute {
            while (serverSocket === srv && !srv.isClosed) {
                val client = try {
                    srv.accept() as SSLSocket
                } catch (_: Exception) {
                    break
                }
                if (clients.size >= 6) {
                    try { client.close() } catch (_: Exception) {}
                    continue
                }
                executor.execute { handleSocket(client) }
            }
        }
    }

    fun stop() {
        val srv = serverSocket
        serverSocket = null
        try { srv?.close() } catch (_: Exception) {}
        for (c in clients.values) c.close()
        clients.clear()
    }

    private fun handleSocket(socket: SSLSocket) {
        try {
            IdentityStore.configureTls13(socket)
            socket.soTimeout = 90_000
            socket.tcpNoDelay = true
            socket.keepAlive = true
            val hostAddr = socket.inetAddress?.hostAddress.orEmpty()
            val isLoopback = hostAddr == "127.0.0.1" || hostAddr == "::1" || hostAddr.startsWith("::ffff:127.")
            val cleanIp = hostAddr.substringBefore('%').removePrefix("::ffff:")
            if (!isLoopback && !InputGuard.isDirectContinuityPeerAddress(cleanIp, lanOnlyStrict = false)) {
                socket.close()
                return
            }
            if (!isLoopback && isHostAllowedPolicy?.invoke(cleanIp) == false) {
                socket.close()
                return
            }

            socket.startHandshake()
            val peerCerts = socket.session.peerCertificates
            if (peerCerts.isEmpty()) {
                socket.close()
                return
            }
            val peerX509 = peerCerts[0] as X509Certificate
            val peerDer = peerX509.encoded
            val peerFp = WireProtocol.sha256Hex(peerDer)
            val peerDerB64 = SessionCipher.encodeBase64(peerDer)

            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)

            if (!completeHttpUpgrade(input, output)) {
                socket.close()
                return
            }

            val session = ClientSession(
                sessionId = UUID.randomUUID().toString(),
                peerCertFingerprint = peerFp,
                remoteIp = if (isLoopback) "127.0.0.1" else cleanIp,
                isUsbLoopback = isLoopback,
                socket = socket,
                output = output,
                peerCertDerBase64 = peerDerB64
            )
            clients[session.sessionId] = session
            listener.onClientConnected(session)
            readFrames(input, session)
        } catch (_: Exception) {
            try { socket.close() } catch (_: Exception) {}
        }
    }

    private fun completeHttpUpgrade(input: InputStream, output: OutputStream): Boolean {
        val headerBuf = ByteArrayOutputStream(1024)
        var state = 0
        while (headerBuf.size() < 8192) {
            val b = input.read()
            if (b < 0) return false
            headerBuf.write(b)
            state = when {
                state == 0 && b == '\r'.code -> 1
                state == 1 && b == '\n'.code -> 2
                state == 2 && b == '\r'.code -> 3
                state == 3 && b == '\n'.code -> 4
                b == '\r'.code -> 1
                else -> 0
            }
            if (state == 4) break
        }
        if (state != 4) return false

        val lines = String(headerBuf.toByteArray(), StandardCharsets.US_ASCII).split("\r\n")
        if (lines.isEmpty() || !lines[0].startsWith("GET ")) return false

        var secKey: String? = null
        var upgradeWs = false
        for (line in lines.drop(1)) {
            val colon = line.indexOf(':')
            if (colon <= 0) continue
            val k = line.substring(0, colon).trim().lowercase()
            val v = line.substring(colon + 1).trim()
            if (k == "sec-websocket-key") secKey = v
            if (k == "upgrade" && v.lowercase().contains("websocket")) upgradeWs = true
        }
        val key = secKey?.takeIf { it.isNotEmpty() && upgradeWs } ?: return false
        val sha1 = MessageDigest.getInstance("SHA-1")
            .digest("${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11".toByteArray(StandardCharsets.US_ASCII))
        val accept = SessionCipher.encodeBase64(sha1)

        val response = "HTTP/1.1 101 Switching Protocols\r\n" +
                "Upgrade: websocket\r\n" +
                "Connection: Upgrade\r\n" +
                "Sec-WebSocket-Accept: $accept\r\n\r\n"
        output.write(response.toByteArray(StandardCharsets.US_ASCII))
        output.flush()
        return true
    }

    private fun readFrames(input: InputStream, session: ClientSession) {
        val assembler = ByteArrayOutputStream()
        var assemblingText = false
        try {
            while (session.isOpen) {
                val b0 = input.read()
                if (b0 < 0) break
                val b1 = input.read()
                if (b1 < 0) break

                val fin = (b0 and 0x80) != 0
                val opcode = b0 and 0x0F
                val masked = (b1 and 0x80) != 0
                var len = (b1 and 0x7F).toLong()

                if (len == 126L) {
                    len = ((readByteExact(input) shl 8) or readByteExact(input)).toLong()
                } else if (len == 127L) {
                    len = 0L
                    repeat(8) { len = (len shl 8) or readByteExact(input).toLong() }
                }

                if (len < 0L || len > WireProtocol.MAX_CONTROL_FRAME_BYTES) break

                val maskKey = if (masked) ByteArray(4).also { readFully(input, it) } else null
                val payload = ByteArray(len.toInt())
                readFully(input, payload)
                if (maskKey != null) {
                    for (i in payload.indices) {
                        payload[i] = (payload[i].toInt() xor maskKey[i and 3].toInt()).toByte()
                    }
                }

                when (opcode) {
                    0x01 -> {
                        if (fin) {
                            listener.onClientMessage(session, String(payload, StandardCharsets.UTF_8))
                        } else {
                            assembler.reset()
                            assembler.write(payload)
                            assemblingText = true
                        }
                    }
                    0x00 -> {
                        if (!assemblingText) break
                        if (assembler.size() + payload.size > WireProtocol.MAX_CONTROL_FRAME_BYTES) break
                        assembler.write(payload)
                        if (fin) {
                            assemblingText = false
                            val full = String(assembler.toByteArray(), StandardCharsets.UTF_8)
                            assembler.reset()
                            listener.onClientMessage(session, full)
                        }
                    }
                    0x08 -> break
                    0x09 -> session.sendPong(payload.take(125).toByteArray())
                    0x0A -> {}
                }
            }
        } catch (_: Exception) {
        } finally {
            clients.remove(session.sessionId)
            session.close()
            listener.onClientDisconnected(session)
        }
    }

    private fun readByteExact(input: InputStream): Int {
        val b = input.read()
        if (b < 0) throw EOFException()
        return b
    }

    private fun readFully(input: InputStream, dest: ByteArray) {
        var off = 0
        while (off < dest.size) {
            val n = input.read(dest, off, dest.size - off)
            if (n <= 0) throw EOFException()
            off += n
        }
    }
}
