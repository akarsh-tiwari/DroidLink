package com.macconnect.app.security

import java.nio.charset.StandardCharsets

internal object VaultStrings {

    fun unpack(encoded: ByteArray, seed: Int): String {
        val out = ByteArray(encoded.size)
        var k = seed and 0xFF
        for (i in encoded.indices) {
            val v = encoded[i].toInt() and 0xFF
            out[i] = (v xor k xor ((i * 37) and 0xFF)).toByte()
            k = ((k * 73) + 19 + i) and 0xFF
        }
        return String(out, StandardCharsets.UTF_8)
    }

    val keystoreProvider: String
        get() = unpack(
            byteArrayOf(
                0x1B.toByte(), 0xF6.toByte(), 0xD7.toByte(), 0x0B.toByte(), 0xA7.toByte(),
                0x83.toByte(), 0x79.toByte(), 0xFC.toByte(), 0x23.toByte(), 0x4D.toByte(),
                0xBC.toByte(), 0x01.toByte(), 0x43.toByte(), 0xBC.toByte(), 0xE4.toByte()
            ),
            0x5A
        )

    val tlsIdentityAlias: String
        get() = unpack(
            byteArrayOf(
                0xFC.toByte(), 0x28.toByte(), 0xC9.toByte(), 0xF9.toByte(), 0x08.toByte(),
                0xB5.toByte(), 0xBA.toByte(), 0x95.toByte(), 0x2E.toByte(), 0xD1.toByte(),
                0x69.toByte(), 0x73.toByte(), 0x38.toByte(), 0x7B.toByte(), 0xFB.toByte(),
                0xD5.toByte(), 0x76.toByte(), 0xA1.toByte(), 0x40.toByte(), 0xC7.toByte(),
                0xC9.toByte(), 0x8C.toByte(), 0x0A.toByte(), 0xEA.toByte()
            ),
            0x91
        )

    val storeCipherAlias: String
        get() = unpack(
            byteArrayOf(
                0x51.toByte(), 0x6B.toByte(), 0x52.toByte(), 0x24.toByte(), 0x85.toByte(),
                0xD2.toByte(), 0x35.toByte(), 0x60.toByte(), 0x9B.toByte(), 0x52.toByte(),
                0xB2.toByte(), 0x90.toByte(), 0xFA.toByte(), 0xEF.toByte(), 0xBD.toByte(),
                0x3C.toByte(), 0xAB.toByte(), 0xF3.toByte(), 0xFC.toByte(), 0xCC.toByte(),
                0xF0.toByte(), 0xC1.toByte(), 0x55.toByte(), 0x12.toByte(), 0xB6.toByte(),
                0x0C.toByte()
            ),
            0x3C
        )

    val hkdfDomainInfo: String
        get() = unpack(
            byteArrayOf(
                0x3A.toByte(), 0x46.toByte(), 0x8F.toByte(), 0x47.toByte(), 0x62.toByte(),
                0x6F.toByte(), 0x20.toByte(), 0x4F.toByte(), 0x80.toByte(), 0xC7.toByte(),
                0xD5.toByte(), 0xA5.toByte(), 0x83.toByte(), 0x70.toByte(), 0xD7.toByte(),
                0x53.toByte(), 0x4E.toByte(), 0x0A.toByte(), 0x67.toByte(), 0x4E.toByte(),
                0x10.toByte(), 0x0F.toByte(), 0xB1.toByte(), 0xD1.toByte(), 0x06.toByte(),
                0x06.toByte(), 0xA6.toByte(), 0x9A.toByte()
            ),
            0x77
        )

    val procStatusPath: String
        get() = unpack(
            byteArrayOf(
                0x6D.toByte(), 0xB0.toByte(), 0x59.toByte(), 0xBE.toByte(), 0xB3.toByte(),
                0xED.toByte(), 0x86.toByte(), 0x3A.toByte(), 0x12.toByte(), 0x8A.toByte(),
                0x58.toByte(), 0x6E.toByte(), 0xB0.toByte(), 0xD7.toByte(), 0x9D.toByte(),
                0x16.toByte(), 0x89.toByte()
            ),
            0x42
        )

    val procMapsPath: String
        get() = unpack(
            byteArrayOf(
                0x9B.toByte(), 0x32.toByte(), 0x4B.toByte(), 0xE0.toByte(), 0x01.toByte(),
                0xAB.toByte(), 0xD0.toByte(), 0xD8.toByte(), 0x0C.toByte(), 0x88.toByte(),
                0xCA.toByte(), 0xD6.toByte(), 0x77.toByte(), 0x08.toByte(), 0xB4.toByte()
            ),
            0xB4
        )

    val tracerPidPrefix: String
        get() = unpack(
            byteArrayOf(
                0x39.toByte(), 0x7F.toByte(), 0x57.toByte(), 0x7D.toByte(), 0xBE.toByte(),
                0x55.toByte(), 0xA8.toByte(), 0x85.toByte(), 0x0D.toByte(), 0xD3.toByte()
            ),
            0x6D
        )

    val fridaMarker: String
        get() = unpack(
            byteArrayOf(0xC1.toByte(), 0xE5.toByte(), 0xF5.toByte(), 0x10.toByte(), 0x3C.toByte()),
            0xA7
        )

    val gumLoopMarker: String
        get() = unpack(
            byteArrayOf(
                0x4E.toByte(), 0x94.toByte(), 0xDF.toByte(), 0x8F.toByte(), 0x75.toByte(),
                0x70.toByte(), 0xD1.toByte(), 0xA4.toByte(), 0xBA.toByte(), 0x62.toByte(),
                0x5E.toByte()
            ),
            0x29
        )

    val xposedBridgeClass: String
        get() = unpack(
            byteArrayOf(
                0x87.toByte(), 0x8E.toByte(), 0xB6.toByte(), 0xEA.toByte(), 0x7E.toByte(),
                0xDF.toByte(), 0x94.toByte(), 0x18.toByte(), 0x7E.toByte(), 0xE9.toByte(),
                0xA0.toByte(), 0xE6.toByte(), 0x2A.toByte(), 0xA8.toByte(), 0x22.toByte(),
                0x64.toByte(), 0xE3.toByte(), 0x03.toByte(), 0x2F.toByte(), 0x83.toByte(),
                0x2C.toByte(), 0x11.toByte(), 0x84.toByte(), 0xC6.toByte(), 0x97.toByte(),
                0x70.toByte(), 0x8F.toByte(), 0x59.toByte(), 0xC9.toByte(), 0x6B.toByte(),
                0x2C.toByte(), 0x6B.toByte(), 0x77.toByte(), 0x9C.toByte(), 0x6D.toByte()
            ),
            0xE3
        )

    val substrateMarker: String
        get() = unpack(
            byteArrayOf(
                0x39.toByte(), 0x1C.toByte(), 0xCC.toByte(), 0x05.toByte(), 0xD6.toByte(),
                0x1D.toByte(), 0x23.toByte(), 0xE0.toByte(), 0x73.toByte(), 0xE0.toByte(),
                0x4E.toByte(), 0x57.toByte()
            ),
            0x55
        )

    val lsplantMarker: String
        get() = unpack(
            byteArrayOf(
                0xE4.toByte(), 0x8D.toByte(), 0xBD.toByte(), 0x97.toByte(), 0xBF.toByte(),
                0xE6.toByte(), 0xBB.toByte()
            ),
            0x88
        )

    val releaseSignerDigest: String
        get() = unpack(
            byteArrayOf(
                0xE7.toByte(), 0xCC.toByte(), 0x52.toByte(), 0x1F.toByte(), 0x95.toByte(),
                0x29.toByte(), 0xA1.toByte(), 0x75.toByte(), 0xBF.toByte(), 0x23.toByte(),
                0xC5.toByte(), 0x60.toByte(), 0xDF.toByte(), 0x9E.toByte(), 0x89.toByte(),
                0xB6.toByte(), 0xAC.toByte(), 0xA1.toByte(), 0xF3.toByte(), 0x05.toByte(),
                0xFA.toByte(), 0x57.toByte(), 0x8C.toByte(), 0xDE.toByte(), 0x41.toByte(),
                0x4F.toByte(), 0xFB.toByte(), 0x4E.toByte(), 0xF1.toByte(), 0x30.toByte(),
                0xF5.toByte(), 0xBE.toByte(), 0x39.toByte(), 0x9D.toByte(), 0xEB.toByte(),
                0xDF.toByte(), 0xF5.toByte(), 0x8F.toByte(), 0xE1.toByte(), 0xF7.toByte(),
                0x8F.toByte(), 0x44.toByte(), 0xC7.toByte(), 0x75.toByte(), 0x19.toByte(),
                0x9D.toByte(), 0xB9.toByte(), 0x80.toByte(), 0x38.toByte(), 0x03.toByte(),
                0x3B.toByte(), 0x55.toByte(), 0x1E.toByte(), 0xE6.toByte(), 0xAD.toByte(),
                0x30.toByte(), 0x86.toByte(), 0x54.toByte(), 0x3B.toByte(), 0xF9.toByte(),
                0x83.toByte(), 0xCE.toByte(), 0xE5.toByte(), 0x0D.toByte()
            ),
            0xD1
        )
}
