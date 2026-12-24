package local.androidrelay.companion.relay

import local.androidrelay.companion.protocol.RelayEnvelope
import local.androidrelay.companion.protocol.RelayMessageKind
import org.json.JSONObject
import java.util.Base64
import java.util.UUID

object RelayEnvelopeCodec {
    fun create(
        kind: RelayMessageKind,
        payload: JSONObject,
        replyTo: String? = null,
        id: String = UUID.randomUUID().toString().lowercase(),
    ): RelayEnvelope = RelayEnvelope(
        version = RelayEnvelope.CURRENT_VERSION,
        id = id,
        sentAtEpochMilliseconds = System.currentTimeMillis(),
        replyTo = replyTo,
        kind = kind,
        payloadBase64 = Base64.getEncoder().encodeToString(payload.toString().encodeToByteArray()),
    )

    fun encode(envelope: RelayEnvelope): ByteArray {
        require(envelope.validate()) { "Invalid relay envelope" }
        return JSONObject().apply {
            put("version", envelope.version)
            put("id", envelope.id)
            put("sentAtEpochMilliseconds", envelope.sentAtEpochMilliseconds)
            put("replyTo", envelope.replyTo ?: JSONObject.NULL)
            put("kind", envelope.kind.wireValue)
            put("payload", envelope.payloadBase64)
        }.toString().encodeToByteArray()
    }

    fun decode(value: ByteArray): RelayEnvelope {
        val json = JSONObject(value.decodeToString())
        val kind = RelayMessageKind.fromWire(json.getString("kind"))
            ?: throw IllegalArgumentException("Unknown relay message kind")
        val reply = if (!json.has("replyTo") || json.isNull("replyTo")) null else json.get("replyTo").also {
            require(it is String) { "Invalid replyTo type" }
        } as String
        val envelope = RelayEnvelope(
            version = json.getInt("version"),
            id = json.getString("id"),
            sentAtEpochMilliseconds = json.getLong("sentAtEpochMilliseconds"),
            replyTo = reply,
            kind = kind,
            payloadBase64 = json.getString("payload"),
        )
        require(envelope.validate()) { "Invalid relay envelope" }
        return envelope
    }

    fun payload(envelope: RelayEnvelope): JSONObject =
        JSONObject(Base64.getDecoder().decode(envelope.payloadBase64).decodeToString())
}
