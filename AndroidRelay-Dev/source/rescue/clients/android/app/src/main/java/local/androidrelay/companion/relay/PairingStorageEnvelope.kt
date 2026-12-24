package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.V2JSON
import org.json.JSONObject
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class PairingStorageEnvelope private constructor(private val key: (create: Boolean) -> SecretKey,
    private val aad: ByteArray, @Suppress("UNUSED_PARAMETER") marker: Unit) {
    constructor(key:(create:Boolean)->SecretKey):this(key,PAIRING_AAD,Unit)
    constructor(aad:ByteArray,key:(create:Boolean)->SecretKey):this(key,aad,Unit)
    companion object {
        private const val GCM_TAG_BYTES = 16
        private const val JSON_OVERHEAD_CHARS = 128
        private const val DEFAULT_MAXIMUM_RECORD_CHARS = 32_768
        private const val MAXIMUM_RECEIPT_CIPHERTEXT_BYTES = V2JSON.MAXIMUM_BYTES + GCM_TAG_BYTES
        private const val MAXIMUM_RECEIPT_BASE64_CHARS = ((MAXIMUM_RECEIPT_CIPHERTEXT_BYTES + 2) / 3) * 4
        internal const val MAXIMUM_RECEIPT_RECORD_CHARS = 2 * MAXIMUM_RECEIPT_BASE64_CHARS + JSON_OVERHEAD_CHARS
        internal val PAIRING_AAD = "local.androidrelay.companion/pairing-storage/v2".toByteArray(Charsets.UTF_8)
    }

    fun seal(plaintext: String): String = seal(plaintext, receipt = false)
    fun open(record: String): String = open(record, receipt = false)
    fun sealReceipt(plaintext: String): String = seal(plaintext, receipt = true)
    fun openReceipt(record: String): String = open(record, receipt = true)

    private fun seal(plaintext: String, receipt: Boolean): String {
        if (receipt) require(plaintext.length <= V2JSON.MAXIMUM_BYTES) { "receipt_storage_size" }
        val bytes = plaintext.toByteArray(Charsets.UTF_8)
        if (receipt) require(bytes.size <= V2JSON.MAXIMUM_BYTES) { "receipt_storage_size" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(true))
        cipher.updateAAD(aad)
        val ciphertext = cipher.doFinal(bytes)
        check(cipher.iv.size == 12)
        val record = JSONObject().put("version", 2)
            .put("iv", Base64.getEncoder().encodeToString(cipher.iv))
            .put("ciphertext", Base64.getEncoder().encodeToString(ciphertext)).toString()
        if (receipt) check(record.length <= MAXIMUM_RECEIPT_RECORD_CHARS) { "receipt_storage_size" }
        else require(record.length <= DEFAULT_MAXIMUM_RECORD_CHARS) { "storage_record_size" }
        return record
    }

    private fun open(record: String, receipt: Boolean): String {
        val maximum = if (receipt) MAXIMUM_RECEIPT_RECORD_CHARS else DEFAULT_MAXIMUM_RECORD_CHARS
        require(record.length in 1..maximum) { "storage_record_size" }
        val value = JSONObject(record)
        require(value.getInt("version") == 2)
        val encodedIV = value.getString("iv")
        val encodedCiphertext = value.getString("ciphertext")
        if (receipt) require(encodedIV.length == 16 && encodedCiphertext.length <= MAXIMUM_RECEIPT_BASE64_CHARS) { "receipt_storage_size" }
        val iv = Base64.getDecoder().decode(encodedIV)
        val ciphertext = Base64.getDecoder().decode(encodedCiphertext)
        require(iv.size == 12 && ciphertext.size >= GCM_TAG_BYTES)
        if (receipt) require(ciphertext.size <= MAXIMUM_RECEIPT_CIPHERTEXT_BYTES) { "receipt_storage_size" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(false), GCMParameterSpec(128, iv))
        cipher.updateAAD(aad)
        val plaintext = cipher.doFinal(ciphertext)
        if (receipt) require(plaintext.size <= V2JSON.MAXIMUM_BYTES) { "receipt_storage_size" }
        return String(plaintext, Charsets.UTF_8)
    }
}
