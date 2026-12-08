package local.androidrelay.companion.protocolv2

import java.util.UUID

object V2Paging {
    fun decode(bytes: ByteArray, budgetBytes: Int = MAXIMUM_RESULT_BYTES): V2Page {
        require(budgetBytes in 4096..MAXIMUM_RESULT_BYTES)
        require(bytes.size <= budgetBytes) { "size" }
        return V2JSON.decode("Page", bytes) as V2Page
    }
    fun encodeReply(page: V2Page, budgetBytes: Int = MAXIMUM_RESULT_BYTES): ByteArray {
        val result = V2JSON.parse(encode(page, budgetBytes))
        return V2JSON.encode(V2ProductReply(requestID = page.requestID, ok = true, result = result))
    }
    const val MAXIMUM_RESULT_BYTES=720896
    fun encode(page: V2Page,budgetBytes: Int=MAXIMUM_RESULT_BYTES): ByteArray {
        require(budgetBytes in 4096..MAXIMUM_RESULT_BYTES)
        return V2JSON.encode(page).also { require(it.size<=budgetBytes) { "size" } }
    }
}
class V2BulkHeader(val transferID: String,val offset: ULong,val length: Int,sha256: ByteArray) {
    val sha256: ByteArray=sha256.copyOf()
    init {
        require(transferID.length==36 && UUID.fromString(transferID).toString()==transferID)
        require(offset<=2147483648uL && length in 1..32768 && length.toULong()<=2147483648uL-offset && sha256.size==32)
    }
    fun encodeHeader(): ByteArray = byteArrayOf(65,82,66,50)+V2Bytes.unhex(transferID.replace("-",""))+V2Bytes.be(offset,8)+V2Bytes.be(length.toULong(),4)+sha256
    fun encodeRecord(payload: ByteArray): ByteArray {
        require(payload.size==length && V2KeySchedule.hash(payload).contentEquals(sha256))
        return encodeHeader()+payload
    }
    companion object {
        const val BYTE_COUNT=64; const val MAXIMUM_CHUNK_BYTES=32768
        fun decodeRecord(data: ByteArray): Pair<V2BulkHeader,ByteArray> {
            require(data.size in 65..32832 && data.copyOfRange(0,4).contentEquals(byteArrayOf(65,82,66,50)))
            val hex=V2Bytes.hex(data.copyOfRange(4,20))
            val id=hex.substring(0,8)+"-"+hex.substring(8,12)+"-"+hex.substring(12,16)+"-"+hex.substring(16,20)+"-"+hex.substring(20)
            val length=V2Bytes.uint(data,28,4); require(length<=32768uL)
            val header=V2BulkHeader(id,V2Bytes.uint(data,20,8),length.toInt(),data.copyOfRange(32,64))
            val payload=data.copyOfRange(64,data.size)
            require(payload.size==header.length && V2KeySchedule.hash(payload).contentEquals(header.sha256))
            return header to payload
        }
    }
}
enum class V2LegacyDisposition { ALLOW_WITH_UPDATE_PROMPT, UPDATE_REQUIRED_FOR_LOCAL_ROUTE, REFUSE_DOWNGRADE }
object V2Compatibility {
    fun legacyDisposition(hasSpokenV2: Boolean,route: V2Transport): V2LegacyDisposition =
        if(hasSpokenV2)V2LegacyDisposition.REFUSE_DOWNGRADE else if(route==V2Transport.LOCAL)V2LegacyDisposition.UPDATE_REQUIRED_FOR_LOCAL_ROUTE else V2LegacyDisposition.ALLOW_WITH_UPDATE_PROMPT
}

object V2HandshakeFrame {
    fun encode(message: V2Wire): ByteArray {
        val json=V2JSON.encode(message)
        require((message is V2Hello || message is V2Finished) && json.size<=8192)
        return byteArrayOf(65,82,72,50)+V2Bytes.be(json.size.toULong(),4)+json
    }
    fun payload(frame: ByteArray): ByteArray {
        require(frame.size in 10..8200 && frame.copyOfRange(0,4).contentEquals(byteArrayOf(65,82,72,50)) && V2Bytes.uint(frame,4,4)==(frame.size-8).toULong())
        return frame.copyOfRange(8,frame.size)
    }
}

object V2PairingIdentity {
    fun fromLegacy(psk: ByteArray, channelID: String): String {
        require(psk.size==32 && channelID.length in 16..128 && Regex("^[A-Za-z0-9_-]+$").matches(channelID))
        val hex=V2Bytes.hex(V2KeySchedule.hmac(psk,"AndroidRelay/v2/pairing-id\u0000".toByteArray()+channelID.toByteArray()).copyOf(16))
        return hex.substring(0,8)+"-"+hex.substring(8,12)+"-"+hex.substring(12,16)+"-"+hex.substring(16,20)+"-"+hex.substring(20)
    }
}
