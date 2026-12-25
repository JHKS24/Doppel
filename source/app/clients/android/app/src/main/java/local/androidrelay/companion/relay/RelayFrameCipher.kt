package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class RelayFrameCipher {
    private val key: SecretKeySpec?
    private val secureSession: V2SecureSession?

    constructor(keyBytes: ByteArray) {
        require(keyBytes.size == KEY_BYTES) { "Relay key must contain 32 bytes" }
        key = SecretKeySpec(keyBytes.copyOf(), "AES")
        secureSession = null
    }

    constructor(secureSession: V2SecureSession) {
        key = null
        this.secureSession = secureSession
    }

    fun seal(plaintext: ByteArray, kind: V2RecordKind): ByteArray {
        V2RecordPayload.decode(plaintext, kind)
        return sealValidated(plaintext, kind)
    }
    internal fun sealValidated(plaintext: ByteArray, kind: V2RecordKind): ByteArray =
        checkNotNull(secureSession) { "handshake_required" }.seal(plaintext, kind)

    fun openRecord(frame: ByteArray): V2OpenedRecord {
        val record = checkNotNull(secureSession) { "handshake_required" }.open(frame)
        val control = if (record.kind == V2RecordKind.SCREEN_CONTROL) V2JSON.parse(record.plaintext).also {
            require(it.size <= 256)
        } else null
        return V2OpenedRecord(record.kind, record.counter, record.plaintext,
            if (control == null) V2RecordPayload.decode(record.plaintext, record.kind) else null, control)
    }

    fun seal(plaintext: ByteArray): ByteArray {
        val nonce = ByteArray(NONCE_BYTES).also(SecureRandom()::nextBytes)
        return seal(plaintext, nonce)
    }

    fun open(frame: ByteArray): ByteArray {
        require(frame.size >= 1 + NONCE_BYTES + TAG_BYTES) { "Invalid relay frame" }
        require(frame[0] == FRAME_VERSION) { "Unsupported relay frame version" }
        val nonce = frame.copyOfRange(1, 1 + NONCE_BYTES)
        val ciphertextAndTag = frame.copyOfRange(1 + NONCE_BYTES, frame.size)
        return try {
            cipher(Cipher.DECRYPT_MODE, nonce).doFinal(ciphertextAndTag)
        } catch (_: AEADBadTagException) {
            throw SecurityException("Relay frame authentication failed")
        }
    }

    internal fun seal(plaintext: ByteArray, nonce: ByteArray): ByteArray {
        require(nonce.size == NONCE_BYTES) { "Invalid relay nonce" }
        val ciphertextAndTag = cipher(Cipher.ENCRYPT_MODE, nonce).doFinal(plaintext)
        return byteArrayOf(FRAME_VERSION) + nonce + ciphertextAndTag
    }

    private fun cipher(mode: Int, nonce: ByteArray): Cipher =
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(mode, checkNotNull(key) { "handshake_required" }, GCMParameterSpec(TAG_BITS, nonce))
        }

    companion object {
        const val KEY_BYTES = 32
        private const val NONCE_BYTES = 12
        private const val TAG_BYTES = 16
        private const val TAG_BITS = TAG_BYTES * 8
        private const val FRAME_VERSION: Byte = 1

        fun fromBase64URL(value: String): RelayFrameCipher {
            val decoded = Base64.getUrlDecoder().decode(value)
            return RelayFrameCipher(decoded)
        }
    }
}
