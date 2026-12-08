package local.androidrelay.companion.protocolv2

import local.androidrelay.companion.protocol.RelayEnvelope
import local.androidrelay.companion.protocol.RelayMessageKind
import local.androidrelay.companion.relay.RelayEnvelopeCodec
import java.util.Base64

object RealtimeScreenV2Adapter {
    const val CAPABILITY = "realtimeScreenV1"
    const val BITRATE_CAPABILITY = "googleScreenBitrateV1"
    const val MAXIMUM_BYTES = 131072
    private val uuid = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
    fun envelope(bytes: ByteArray): RelayEnvelope {
        require(bytes.size in 1..MAXIMUM_BYTES) { "size" }
        V2JSON.parse(bytes)
        val envelope = RelayEnvelopeCodec.decode(bytes)
        require(envelope.kind == RelayMessageKind.SCREEN_SIGNAL && envelope.replyTo == null) { "invalid" }
        val payload = V2JSON.parse(Base64.getDecoder().decode(envelope.payloadBase64))
        require(payload["format"] == "google-video-v1" &&
            (payload["resourceID"] as? String)?.matches(Regex("[0-9a-f]{32}")) == true &&
            (payload["session"] as? String)?.matches(uuid) == true) { "invalid" }
        require(payload["type"] in setOf("offer", "answer", "candidate", "stop", "refresh", "stats", "failed", "bitrate", "bitrateApplied")) { "invalid" }
        if (payload["type"] in setOf("bitrate", "bitrateApplied")) {
            require(v2Long(payload["bitrate"]) in 2_000_000L..20_000_000L &&
                (payload["requestID"] as? String)?.matches(uuid) == true &&
                (payload["reason"] == null || payload["type"] == "bitrateApplied" && payload["reason"] == "unavailable")) { "invalid" }
        }
        return envelope
    }
    fun requireDirection(envelope: RelayEnvelope, sender: V2Role) {
        val type = RelayEnvelopeCodec.payload(envelope).getString("type")
        val allowed = if (sender == V2Role.MAC) setOf("offer", "candidate", "stop", "refresh", "bitrate")
            else setOf("answer", "candidate", "stop", "stats", "failed", "bitrateApplied")
        require(type in allowed) { "invalid" }
    }
}
