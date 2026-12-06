package com.macconnect.app.security

import android.util.Base64
import java.nio.charset.StandardCharsets
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.SecureRandom
import java.security.spec.X509EncodedKeySpec
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Ephemeral X25519 ECDH key agreement + RFC 5869 HKDF-SHA256 + AES-256-GCM authenticated encryption.
 * Raw 32-byte X25519 public keys and combined `[12-byte IV || ciphertext || 16-byte GCM tag]` wire layout
 * match Apple Silicon `CryptoKit` (`Curve25519.KeyAgreement` + `HKDF<SHA256>` + `AES.GCM`) byte-for-byte.
 */
class SessionCipher private constructor(
    private val keyBytes: ByteArray,
    private val contextBinding: ByteArray
) {
    private val rng = SecureRandom()

    fun seal(plaintext: ByteArray): ByteArray {
        val iv = ByteArray(NONCE_BYTES).also { rng.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.ENCRYPT_MODE,
            SecretKeySpec(keyBytes, "AES"),
            GCMParameterSpec(TAG_BITS, iv)
        )
        cipher.updateAAD(contextBinding)
        val bodyAndTag = cipher.doFinal(plaintext)
        val combined = ByteArray(iv.size + bodyAndTag.size)
        System.arraycopy(iv, 0, combined, 0, iv.size)
        System.arraycopy(bodyAndTag, 0, combined, iv.size, bodyAndTag.size)
        return combined
    }

    fun open(combined: ByteArray): ByteArray? {
        if (combined.size < NONCE_BYTES + (TAG_BITS / 8)) return null
        return try {
            val iv = combined.copyOfRange(0, NONCE_BYTES)
            val bodyAndTag = combined.copyOfRange(NONCE_BYTES, combined.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(keyBytes, "AES"),
                GCMParameterSpec(TAG_BITS, iv)
            )
            cipher.updateAAD(contextBinding)
            cipher.doFinal(bodyAndTag)
        } catch (_: Exception) {
            null
        }
    }

    fun sealUtf8Base64(text: String): String {
        val raw = seal(text.toByteArray(StandardCharsets.UTF_8))
        return encodeBase64(raw)
    }

    fun openUtf8Base64(b64: String): String? {
        val raw = decodeBase64(b64) ?: return null
        val clear = open(raw) ?: return null
        return String(clear, StandardCharsets.UTF_8)
    }

    class EphemeralHandshake {
        private val keyPair: KeyPair? = try {
            KeyPairGenerator.getInstance("X25519").generateKeyPair()
        } catch (_: Exception) {
            null
        }

        val publicKeyBase64: String? = keyPair?.public?.encoded?.let { spki ->
            if (spki.size >= RAW_KEY_BYTES) {
                encodeBase64(spki.copyOfRange(spki.size - RAW_KEY_BYTES, spki.size))
            } else null
        }

        fun derivePeerCipher(
            peerPublicBase64: String?,
            localCertFingerprint: String,
            peerCertFingerprint: String
        ): SessionCipher? {
            val kp = keyPair ?: return null
            val peerRaw = peerPublicBase64?.let(::decodeBase64) ?: return null
            if (peerRaw.size != RAW_KEY_BYTES) return null

            return try {
                val peerSpki = X25519_SPKI_PREFIX + peerRaw
                val kf = KeyFactory.getInstance("X25519")
                val peerPub = kf.generatePublic(X509EncodedKeySpec(peerSpki))

                val ka = KeyAgreement.getInstance("X25519")
                ka.init(kp.private)
                ka.doPhase(peerPub, true)
                val sharedSecret = ka.generateSecret()

                val fpA = localCertFingerprint.uppercase()
                val fpB = peerCertFingerprint.uppercase()
                val orderedTranscript = if (fpA < fpB) "$fpA:$fpB" else "$fpB:$fpA"
                val salt = orderedTranscript.toByteArray(StandardCharsets.UTF_8)
                val info = VaultStrings.hkdfDomainInfo.toByteArray(StandardCharsets.UTF_8)
                val aesKey = hkdfSha256(sharedSecret, salt, info, 32)
                SessionCipher(aesKey, salt)
            } catch (_: Exception) {
                null
            }
        }
    }

    companion object {
        private const val NONCE_BYTES = 12
        private const val TAG_BITS = 128
        private const val RAW_KEY_BYTES = 32

        // RFC 8410 ASN.1 SubjectPublicKeyInfo prefix for raw 32-byte X25519 public keys
        private val X25519_SPKI_PREFIX = byteArrayOf(
            0x30, 0x2A, 0x30, 0x05, 0x06, 0x03, 0x2B, 0x65, 0x6E, 0x03, 0x21, 0x00
        )

        fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, outLen: Int): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            val actualSalt = if (salt.isEmpty()) ByteArray(32) else salt
            mac.init(SecretKeySpec(actualSalt, "HmacSHA256"))
            val prk = mac.doFinal(ikm)

            val out = ByteArray(outLen)
            var t = ByteArray(0)
            var offset = 0
            var counter = 1
            while (offset < outLen) {
                mac.init(SecretKeySpec(prk, "HmacSHA256"))
                mac.update(t)
                mac.update(info)
                mac.update(counter.toByte())
                t = mac.doFinal()
                val copyLen = minOf(t.size, outLen - offset)
                System.arraycopy(t, 0, out, offset, copyLen)
                offset += copyLen
                counter++
            }
            return out
        }

        internal fun encodeBase64(bytes: ByteArray): String {
            return try {
                java.util.Base64.getEncoder().encodeToString(bytes)
            } catch (_: Throwable) {
                Base64.encodeToString(bytes, Base64.NO_WRAP)
            }
        }

        internal fun decodeBase64(raw: String): ByteArray? {
            return try {
                java.util.Base64.getDecoder().decode(raw.trim())
            } catch (_: Throwable) {
                try {
                    Base64.decode(raw.trim(), Base64.DEFAULT)
                } catch (_: Throwable) {
                    null
                }
            }
        }
    }
}
