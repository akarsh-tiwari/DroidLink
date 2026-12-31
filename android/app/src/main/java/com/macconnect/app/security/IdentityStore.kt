package com.macconnect.app.security

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.google.gson.annotations.SerializedName
import com.google.gson.reflect.TypeToken
import com.macconnect.app.protocol.InputGuard
import com.macconnect.app.protocol.WireProtocol
import java.io.ByteArrayInputStream
import java.io.File
import java.math.BigInteger
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.Signature
import java.security.cert.CertificateException
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509ExtendedTrustManager
import javax.net.ssl.X509KeyManager
import javax.net.ssl.X509TrustManager
import javax.security.auth.x500.X500Principal

data class TrustedMacDevice(
    @SerializedName("deviceId") val deviceId: String,
    @SerializedName("name") val name: String,
    @SerializedName("model") val model: String,
    @SerializedName("certFingerprint") val certFingerprint: String,
    @SerializedName("lastKnownIp") val lastKnownIp: String?,
    @SerializedName("controlPort") val controlPort: Int,
    @SerializedName("transferPort") val transferPort: Int,
    @SerializedName("pairedAtMs") val pairedAtMs: Long,
    @SerializedName("lastSeenAtMs") val lastSeenAtMs: Long,
    @SerializedName("friendlyLabel") val friendlyLabel: String? = null,
    @SerializedName("mdnsHostname") val mdnsHostname: String? = null,
    @SerializedName("connectionPriority") val connectionPriority: Int = 100,
    @SerializedName("certDERBase64") val certDERBase64: String? = null
) {
    val displayLabel: String get() = friendlyLabel?.takeIf { it.isNotBlank() } ?: name
    val deviceName: String get() = name
    val wsPort: Int get() = controlPort
    val filePort: Int get() = transferPort
    val pinnedCertSha256: String get() = certFingerprint
    val lastConnectedAt: Long get() = lastSeenAtMs
}

interface TrustStoreBackend {
    fun getDeviceId(): String
    fun loadTrustedMacs(): List<TrustedMacDevice>
    fun saveTrustedMacs(list: List<TrustedMacDevice>)
    fun clearTrustedMacs()
}

class EncryptedPrefsTrustStore(context: Context) : TrustStoreBackend {
    private val appCtx = context.applicationContext
    private val prefs = appCtx.getSharedPreferences("macconnect_trust_vault", Context.MODE_PRIVATE)
    private val datastoreDir = File(appCtx.filesDir, "datastore").apply { mkdirs() }
    private val datastoreFile = File(datastoreDir, "trusted_macs_v121.enc")

    override fun getDeviceId(): String {
        val existing = prefs.getString("device_uuid", null)
        if (existing != null && InputGuard.isSafeIdentifier(existing)) return existing
        val fresh = UUID.randomUUID().toString()
        prefs.edit().putString("device_uuid", fresh).commit()
        return fresh
    }

    override fun loadTrustedMacs(): List<TrustedMacDevice> {
        val sealedFromFile = try {
            if (datastoreFile.exists()) datastoreFile.readText(StandardCharsets.UTF_8).trim().takeIf { it.isNotEmpty() } else null
        } catch (_: Exception) {
            null
        }
        val sealedBlob = sealedFromFile ?: prefs.getString("trusted_peers_gcm", null) ?: return emptyList()
        val json = unsealFromKeystore(sealedBlob) ?: return emptyList()
        return try {
            val listType = object : TypeToken<List<TrustedMacDevice>>() {}.type
            val parsed = WireProtocol.gson.fromJson<List<TrustedMacDevice>>(json, listType) ?: emptyList()
            parsed.filter { InputGuard.isValidSha256Hex(it.certFingerprint) && InputGuard.isSafeIdentifier(it.deviceId) }
        } catch (_: Exception) {
            emptyList()
        }
    }

    override fun saveTrustedMacs(list: List<TrustedMacDevice>) {
        val json = WireProtocol.gson.toJson(list)
        val sealedBlob = sealWithKeystore(json) ?: return
        prefs.edit().putString("trusted_peers_gcm", sealedBlob).commit()
        try {
            val tmp = File(datastoreDir, "trusted_macs_v121.tmp")
            tmp.writeText(sealedBlob, StandardCharsets.UTF_8)
            if (!tmp.renameTo(datastoreFile)) {
                datastoreFile.writeText(sealedBlob, StandardCharsets.UTF_8)
                tmp.delete()
            }
        } catch (_: Exception) {
        }
    }

    override fun clearTrustedMacs() {
        prefs.edit().remove("trusted_peers_gcm").commit()
        try { datastoreFile.delete() } catch (_: Exception) {}
    }

    private fun getOrCreateStoreKey(): SecretKey? {
        return try {
            val provider = VaultStrings.keystoreProvider
            val alias = VaultStrings.storeCipherAlias
            val ks = KeyStore.getInstance(provider).apply { load(null) }
            if (!ks.containsAlias(alias)) {
                val kg = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, provider)
                val spec = KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
                )
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build()
                kg.init(spec)
                kg.generateKey()
            }
            ks.getKey(alias, null) as? SecretKey
        } catch (_: Exception) {
            null
        }
    }

    private fun sealWithKeystore(clearText: String): String? {
        val key = getOrCreateStoreKey() ?: return null
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            val ct = cipher.doFinal(clearText.toByteArray(StandardCharsets.UTF_8))
            val packed = ByteArray(1 + iv.size + ct.size)
            packed[0] = iv.size.toByte()
            System.arraycopy(iv, 0, packed, 1, iv.size)
            System.arraycopy(ct, 0, packed, 1 + iv.size, ct.size)
            SessionCipher.encodeBase64(packed)
        } catch (_: Exception) {
            null
        }
    }

    private fun unsealFromKeystore(encoded: String): String? {
        val key = getOrCreateStoreKey() ?: return null
        val packed = SessionCipher.decodeBase64(encoded) ?: return null
        if (packed.size < 14) return null
        return try {
            val ivLen = packed[0].toInt() and 0xFF
            if (ivLen !in 12..16 || packed.size <= 1 + ivLen + 16) return null
            val iv = packed.copyOfRange(1, 1 + ivLen)
            val ct = packed.copyOfRange(1 + ivLen, packed.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            String(cipher.doFinal(ct), StandardCharsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }
}

class InMemoryTrustStore(
    private val id: String = "android-test-${UUID.randomUUID().toString().take(8)}"
) : TrustStoreBackend {
    private var macs: List<TrustedMacDevice> = emptyList()
    override fun getDeviceId(): String = id
    @Synchronized override fun loadTrustedMacs(): List<TrustedMacDevice> = macs
    @Synchronized override fun saveTrustedMacs(list: List<TrustedMacDevice>) { macs = list }
    @Synchronized override fun clearTrustedMacs() { macs = emptyList() }
}

class IdentityStore private constructor(
    private val store: TrustStoreBackend,
    private val privateKey: PrivateKey,
    val certificate: X509Certificate
) {
    val localDeviceId: String get() = store.getDeviceId()
    val certificateFingerprint: String = WireProtocol.sha256Hex(certificate.encoded)

    @Synchronized
    fun loadTrustedDevices(): List<TrustedMacDevice> =
        store.loadTrustedMacs().sortedWith(
            compareBy<TrustedMacDevice> { it.connectionPriority }
                .thenByDescending { it.lastSeenAtMs }
        )

    @Synchronized
    fun isTrusted(fingerprint: String): TrustedMacDevice? {
        val target = fingerprint.uppercase()
        return store.loadTrustedMacs().firstOrNull { it.certFingerprint.uppercase() == target }
    }

    @Synchronized
    fun findTrustedById(deviceId: String): TrustedMacDevice? {
        return store.loadTrustedMacs().firstOrNull { it.deviceId == deviceId }
    }

    @Synchronized
    fun saveTrustedDevice(device: TrustedMacDevice) {
        val mutable = store.loadTrustedMacs().toMutableList()
        val existingMatch = mutable.firstOrNull { existing ->
            existing.deviceId == device.deviceId ||
                existing.certFingerprint.equals(device.certFingerprint, ignoreCase = true)
        }
        mutable.removeAll { existing ->
            existing.deviceId == device.deviceId ||
                existing.certFingerprint.equals(device.certFingerprint, ignoreCase = true) ||
                (device.lastKnownIp != null && existing.lastKnownIp == device.lastKnownIp &&
                    existing.name.equals(device.name, ignoreCase = true))
        }
        val merged = device.copy(
            certFingerprint = device.certFingerprint.uppercase(),
            lastKnownIp = device.lastKnownIp?.takeIf { it.isNotBlank() && it != "127.0.0.1" } ?: existingMatch?.lastKnownIp,
            friendlyLabel = device.friendlyLabel ?: existingMatch?.friendlyLabel,
            mdnsHostname = device.mdnsHostname ?: existingMatch?.mdnsHostname,
            connectionPriority = if (device.connectionPriority != 100) device.connectionPriority else (existingMatch?.connectionPriority ?: 100),
            certDERBase64 = device.certDERBase64?.takeIf { it.isNotBlank() } ?: existingMatch?.certDERBase64
        )
        mutable.add(0, merged)
        store.saveTrustedMacs(mutable)
    }

    @Synchronized
    fun updateHostProfile(
        deviceId: String,
        friendlyLabel: String? = null,
        mdnsHostname: String? = null,
        connectionPriority: Int? = null
    ): TrustedMacDevice? {
        val current = store.loadTrustedMacs()
        var updatedItem: TrustedMacDevice? = null
        val next = current.map { mac ->
            if (mac.deviceId != deviceId) {
                mac
            } else {
                val cleanedLabel = friendlyLabel?.trim()?.take(48)?.ifEmpty { null }
                val cleanedHost = mdnsHostname?.trim()?.take(128)?.ifEmpty { null }
                val clampedPriority = connectionPriority?.coerceIn(1, 999)
                mac.copy(
                    friendlyLabel = if (friendlyLabel != null) cleanedLabel else mac.friendlyLabel,
                    mdnsHostname = if (mdnsHostname != null) cleanedHost else mac.mdnsHostname,
                    connectionPriority = clampedPriority ?: mac.connectionPriority
                ).also { updatedItem = it }
            }
        }
        if (updatedItem != null) {
            store.saveTrustedMacs(next)
        }
        return updatedItem
    }

    @Synchronized
    fun revokeTrustedDevice(deviceId: String) {
        val filtered = store.loadTrustedMacs().filterNot { it.deviceId == deviceId }
        store.saveTrustedMacs(filtered)
    }

    @Synchronized
    fun clearAllTrustedDevices() {
        store.clearTrustedMacs()
    }

    fun createKeyManager(): X509ExtendedKeyManager {
        val alias = VaultStrings.tlsIdentityAlias
        return object : X509ExtendedKeyManager() {
            override fun getClientAliases(keyType: String?, issuers: Array<out java.security.Principal>?) = arrayOf(alias)
            override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out java.security.Principal>?, socket: Socket?) = alias
            override fun chooseEngineClientAlias(keyType: Array<out String>?, issuers: Array<out java.security.Principal>?, engine: SSLEngine?) = alias
            override fun getServerAliases(keyType: String?, issuers: Array<out java.security.Principal>?) = arrayOf(alias)
            override fun chooseServerAlias(keyType: String?, issuers: Array<out java.security.Principal>?, socket: Socket?) = alias
            override fun chooseEngineServerAlias(keyType: String?, issuers: Array<out java.security.Principal>?, engine: SSLEngine?) = alias
            override fun getCertificateChain(requestedAlias: String?): Array<X509Certificate> = arrayOf(certificate)
            override fun getPrivateKey(requestedAlias: String?): PrivateKey = privateKey
        }
    }

    fun createSslContext(
        requireAlreadyTrusted: Boolean = false,
        onPeerCertificate: ((String) -> Unit)? = null,
        onPeerCertificateDer: ((ByteArray) -> Unit)? = null
    ): Pair<SSLContext, X509TrustManager> {
        val keyManager = createKeyManager()

        val trustManager = object : X509ExtendedTrustManager() {
            private fun verifyChain(chain: Array<out X509Certificate>?) {
                if (chain.isNullOrEmpty()) throw CertificateException("Missing peer X.509 certificate")
                val der = chain[0].encoded
                val fp = WireProtocol.sha256Hex(der)
                if (requireAlreadyTrusted && isTrusted(fp) == null) {
                    throw CertificateException("Untrusted peer fingerprint: $fp")
                }
                onPeerCertificateDer?.invoke(der)
                onPeerCertificate?.invoke(fp)
            }

            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = verifyChain(chain)
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = verifyChain(chain)
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = verifyChain(chain)
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = verifyChain(chain)
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = verifyChain(chain)
            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = verifyChain(chain)
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }

        val ctx = try {
            SSLContext.getInstance("TLSv1.3")
        } catch (_: Exception) {
            SSLContext.getInstance("TLS")
        }
        ctx.init(arrayOf<X509KeyManager>(keyManager), arrayOf<X509TrustManager>(trustManager), SecureRandom())
        return ctx to trustManager
    }

    companion object {
        fun pemString(derBase64: String): String {
            val compact = derBase64.filterNot { it.isWhitespace() }
            if (compact.isEmpty() || SessionCipher.decodeBase64(compact) == null) return ""
            return "-----BEGIN CERTIFICATE-----\n${compact.chunked(64).joinToString("\n")}\n-----END CERTIFICATE-----"
        }

        fun derBase64FromPem(pem: String): String? {
            val body = pem
                .replace("-----BEGIN CERTIFICATE-----", "")
                .replace("-----END CERTIFICATE-----", "")
                .filterNot { it.isWhitespace() }
            if (body.isEmpty() || SessionCipher.decodeBase64(body) == null) return null
            return body
        }

        fun configureTls13(serverSocket: SSLServerSocket) {
            val supported = serverSocket.supportedProtocols.toSet()
            val selected = listOf("TLSv1.3", "TLSv1.2").filter { supported.contains(it) }
            if (selected.isNotEmpty()) serverSocket.enabledProtocols = selected.toTypedArray()
        }

        fun configureTls13(socket: SSLSocket) {
            val supported = socket.supportedProtocols.toSet()
            val selected = listOf("TLSv1.3", "TLSv1.2").filter { supported.contains(it) }
            if (selected.isNotEmpty()) socket.enabledProtocols = selected.toTypedArray()
        }

        fun fromAndroidKeystore(context: Context): IdentityStore {
            val provider = VaultStrings.keystoreProvider
            val alias = VaultStrings.tlsIdentityAlias
            val store = EncryptedPrefsTrustStore(context)
            val ks = KeyStore.getInstance(provider).apply { load(null) }

            if (!ks.containsAlias(alias)) {
                val kpg = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, provider)
                val spec = KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY
                )
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_NONE)
                    .setCertificateSubject(X500Principal("CN=Mac-connect-${Build.MODEL.take(32)}"))
                    .setCertificateSerialNumber(BigInteger(128, SecureRandom()).abs().max(BigInteger.ONE))
                    .setCertificateNotBefore(Date(System.currentTimeMillis() - 3600_000L))
                    .setCertificateNotAfter(Date(System.currentTimeMillis() + 315_360_000_000L))
                    .build()
                kpg.initialize(spec)
                kpg.generateKeyPair()
            }

            val priv = ks.getKey(alias, null) as PrivateKey
            val cert = ks.getCertificate(alias) as X509Certificate
            return IdentityStore(store, priv, cert)
        }

        fun createEphemeralForTest(
            commonName: String = "MacConnect-JVM-Peer",
            store: TrustStoreBackend = InMemoryTrustStore()
        ): IdentityStore {
            val kpg = KeyPairGenerator.getInstance("EC")
            kpg.initialize(ECGenParameterSpec("secp256r1"), SecureRandom())
            val kp = kpg.generateKeyPair()
            val der = DerCertificateEncoder.encodeSelfSignedP256(kp.private, kp.public as ECPublicKey, commonName)
            val cert = CertificateFactory.getInstance("X.509")
                .generateCertificate(ByteArrayInputStream(der)) as X509Certificate
            return IdentityStore(store, kp.private, cert)
        }
    }
}

internal object DerCertificateEncoder {
    fun encodeSelfSignedP256(privateKey: PrivateKey, publicKey: ECPublicKey, commonName: String): ByteArray {
        val serial = ByteArray(16).also {
            SecureRandom().nextBytes(it)
            it[0] = (it[0].toInt() and 0x7F).toByte()
            if (it[0].toInt() == 0) it[0] = 1
        }
        val now = System.currentTimeMillis()
        val notBefore = Date(now - 3600_000L)
        val notAfter = Date(now + 10L * 365 * 24 * 3600 * 1000L)

        val ecdsaSha256Oid = byteArrayOf(0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x04, 0x03, 0x02)
        val ecPubKeyOid = byteArrayOf(0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x02, 0x01)
        val prime256v1Oid = byteArrayOf(0x2A, 0x86.toByte(), 0x48, 0xCE.toByte(), 0x3D, 0x03, 0x01, 0x07)
        val cnOid = byteArrayOf(0x55, 0x04, 0x03)

        val sigAlg = seq(oid(ecdsaSha256Oid))
        val name = seq(set(seq(oid(cnOid) + utf8(commonName.take(60)))))
        val validity = seq(genTime(notBefore) + genTime(notAfter))

        val x = fixed32(publicKey.w.affineX.toByteArray())
        val y = fixed32(publicKey.w.affineY.toByteArray())
        val spki = seq(seq(oid(ecPubKeyOid) + oid(prime256v1Oid)) + bitString(byteArrayOf(0x04) + x + y))

        val tbs = seq(explicit(0, integer(byteArrayOf(0x02))) + integer(serial) + sigAlg + name + validity + name + spki)

        val signer = Signature.getInstance("SHA256withECDSA")
        signer.initSign(privateKey)
        signer.update(tbs)
        return seq(tbs + sigAlg + bitString(signer.sign()))
    }

    private fun fixed32(raw: ByteArray): ByteArray {
        val stripped = raw.dropWhile { it == 0.toByte() }.toByteArray()
        return ByteArray(32 - stripped.size) + stripped.takeLast(32).toByteArray()
    }

    private fun len(n: Int): ByteArray {
        if (n < 0x80) return byteArrayOf(n.toByte())
        val buf = mutableListOf<Byte>()
        var v = n
        while (v > 0) {
            buf.add(0, (v and 0xFF).toByte())
            v = v ushr 8
        }
        return byteArrayOf((0x80 or buf.size).toByte()) + buf.toByteArray()
    }

    private fun tag(t: Int, content: ByteArray): ByteArray = byteArrayOf(t.toByte()) + len(content.size) + content
    private fun seq(c: ByteArray) = tag(0x30, c)
    private fun set(c: ByteArray) = tag(0x31, c)
    private fun oid(c: ByteArray) = tag(0x06, c)
    private fun utf8(s: String) = tag(0x0C, s.toByteArray(StandardCharsets.UTF_8))
    private fun bitString(c: ByteArray) = tag(0x03, byteArrayOf(0x00) + c)
    private fun explicit(n: Int, c: ByteArray) = tag(0xA0 or n, c)
    private fun integer(c: ByteArray): ByteArray {
        val prefixed = if (c.isNotEmpty() && (c[0].toInt() and 0x80) != 0) byteArrayOf(0) + c else c
        return tag(0x02, prefixed)
    }

    private fun genTime(d: Date): ByteArray {
        val fmt = SimpleDateFormat("yyyyMMddHHmmss'Z'", Locale.US).apply { timeZone = TimeZone.getTimeZone("UTC") }
        return tag(0x18, fmt.format(d).toByteArray(StandardCharsets.US_ASCII))
    }
}
