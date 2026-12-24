package local.androidrelay.companion.relay

import local.androidrelay.companion.protocol.RelayEnvelope
import local.androidrelay.companion.protocol.RelayMessageKind
import java.nio.ByteBuffer
import java.util.Base64
import org.json.JSONObject

class RelayTunnelRecord(val id: String, val sentAtEpochMilliseconds: Long, val tunnelID: String,
                        val sequence: Long, data: ByteArray) {
    private val bytes = data.copyOf()
    val data: ByteArray get() = bytes.copyOf()
    internal fun appendData(target: ByteBuffer) { target.put(bytes) }
    internal val size get() = bytes.size
    init {
        require(id.length in 1..128 && id.all { it.isIDCharacter() || it == '.' })
        require(tunnelID.length in 1..64 && tunnelID.all { it.isIDCharacter() })
        require(sentAtEpochMilliseconds >= 0 && sequence >= 0 && data.size in 1..32768)
    }
    private fun Char.isIDCharacter() = this in 'a'..'z' || this in 'A'..'Z' || this in '0'..'9' || this == '-' || this == '_'
}

object RelayTunnelWire {
    const val FORMAT = "tunnel-binary-v1"
    private val magic = byteArrayOf(0x52, 0x54, 0x44, 0x31)
    fun encodeRecord(record: RelayTunnelRecord): ByteArray {
        val id = record.id.toByteArray(Charsets.US_ASCII)
        val tunnel = record.tunnelID.toByteArray(Charsets.US_ASCII)
        val output = ByteBuffer.allocate(22 + id.size + tunnel.size + record.size).put(magic)
            .putLong(record.sentAtEpochMilliseconds).putLong(record.sequence)
            .put(id.size.toByte()).put(tunnel.size.toByte()).put(id).put(tunnel)
        record.appendData(output)
        return output.array()
    }
    fun decodeRecord(bytes: ByteArray): RelayTunnelRecord? {
        if (bytes.size < 4 || !bytes.copyOfRange(0, 4).contentEquals(magic)) return null
        require(bytes.size in 23..32982)
        val input = ByteBuffer.wrap(bytes).apply { position(4) }
        val timestamp = input.long; val sequence = input.long
        val idLength = input.get().toInt() and 255; val tunnelLength = input.get().toInt() and 255
        require(input.remaining() > idLength + tunnelLength)
        fun string(length: Int) = ByteArray(length).also(input::get).toString(Charsets.US_ASCII)
        val id = string(idLength); val tunnel = string(tunnelLength)
        return RelayTunnelRecord(id, timestamp, tunnel, sequence, ByteArray(input.remaining()).also(input::get))
    }

    fun encode(envelope: RelayEnvelope): ByteArray {
        require(envelope.kind == RelayMessageKind.TUNNEL_DATA && envelope.replyTo == null && envelope.validate())
        val payload = RelayEnvelopeCodec.payload(envelope)
        return encodeRecord(RelayTunnelRecord(envelope.id, envelope.sentAtEpochMilliseconds,
            payload.getString("tunnelID"), payload.getLong("sequence"), Base64.getDecoder().decode(payload.getString("data"))))
    }
    fun decode(bytes: ByteArray): RelayEnvelope? {
        val record = decodeRecord(bytes) ?: return null
        val payload = JSONObject().put("tunnelID", record.tunnelID).put("sequence", record.sequence)
            .put("data", Base64.getEncoder().encodeToString(record.data))
        return RelayEnvelope(1, record.id, record.sentAtEpochMilliseconds, null, RelayMessageKind.TUNNEL_DATA,
            Base64.getEncoder().encodeToString(payload.toString().toByteArray())).also { require(it.validate()) }
    }
}
