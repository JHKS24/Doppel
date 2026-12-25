package local.androidrelay.companion.protocolv2

import local.androidrelay.companion.maccontrol.*
import local.androidrelay.companion.protocol.RelayEnvelope
import local.androidrelay.companion.protocol.RelayMessageKind
import local.androidrelay.companion.relay.RelayEnvelopeCodec
import java.util.Base64

object MacControlV2Adapter {
    const val CAPABILITY = "macControlV1"
    const val MAXIMUM_BYTES = V2JSON.MAXIMUM_BYTES
    private val SESSION_ID = Regex("[0-9a-f]{32}")
    private val SESSION_UUID = Regex("[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")

    fun sessionUUID(sessionID: String): String {
        require(sessionID.matches(SESSION_ID)) { "invalid" }
        return listOf(sessionID.substring(0, 8), sessionID.substring(8, 12), sessionID.substring(12, 16),
            sessionID.substring(16, 20), sessionID.substring(20)).joinToString("-")
    }

    fun envelope(bytes: ByteArray, kind: V2RecordKind): RelayEnvelope {
        require(bytes.size in 1..MAXIMUM_BYTES) { "size" }
        V2JSON.parse(bytes)
        val envelope = RelayEnvelopeCodec.decode(bytes)
        val payload = V2JSON.parse(Base64.getDecoder().decode(envelope.payloadBase64))
        require(payload["format"] == MacControlPolicy.FORMAT) { "invalid" }
        when (kind) {
            V2RecordKind.MAC_CONTROL_REQUEST -> {
                require(envelope.kind == RelayMessageKind.MAC_CONTROL_REQUEST && envelope.replyTo == null) { "invalid" }
                val request = v2Object(payload["request"])
                require(request.keys.all { it in setOf("action", "sequence", "session", "expiresAtEpochMilliseconds", "value", "muted", "outputID", "outputRevision", "findToken", "findSound", "input", "media", "artwork", "notifications", "permission", "helper", "dopp", "clipboard") }) { "invalid" }
                val action = MacControlAction.fromWire(v2String(request["action"])) ?: error("invalid")
                require(v2Long(request["sequence"]) > 0 &&
                    v2String(request["session"]).matches(SESSION_UUID)) { "invalid" }
                v2Long(request["expiresAtEpochMilliseconds"])
                val value = request["value"]?.let { (it as? Number)?.toDouble() ?: error("invalid") }
                val muted = request["muted"]?.let(::v2Boolean)
                val input = request["input"]?.let { raw ->
                    val i = v2Object(raw)
                    require(i.keys.all { it in setOf("token", "operation", "dx", "dy", "button", "down", "phase") })
                    MacTrackpadInput(v2String(i["token"]), v2String(i["operation"]),
                        i["dx"]?.let { (it as? Number)?.toDouble() ?: error("invalid") }, i["dy"]?.let { (it as? Number)?.toDouble() ?: error("invalid") },
                        i["button"]?.let(::v2String), i["down"]?.let(::v2Boolean), i["phase"]?.let(::v2String))
                }
                val media = request["media"]?.let { raw ->
                    val m = v2Object(raw); require(m.keys.all { it in setOf("playerID", "revision", "operation", "position") })
                    MacMediaInput(v2String(m["playerID"]), v2String(m["revision"]), v2String(m["operation"]),
                        m["position"]?.let { (it as? Number)?.toDouble() ?: error("invalid") })
                }
                require(MacControlPolicy.normalize(MacControlCommand(action, value, muted, request["outputID"]?.let(::v2String),
                    request["outputRevision"]?.let(::v2String), request["findToken"]?.let(::v2String), input, media,
                    request["notifications"]?.let { MacNotificationJson.input(v2Object(it)) },
                    request["permission"]?.let { local.androidrelay.companion.permissions.PermissionRequestInput.fromMap(v2Object(it)) },
                    request["helper"]?.let { local.androidrelay.companion.helper.HelperWireRequest(RelayEnvelopeCodec.payload(envelope).getJSONObject("request").getJSONObject("helper")) },
                    request["dopp"]?.let {
                        val q = v2Object(it)
                        DoppChatQuery(q["cursor"]?.let(::v2String), q["question"]?.let(::v2String),
                            q["offset"]?.let { value -> Math.toIntExact(v2Long(value)) })
                    }, clipboard = request["clipboard"]?.let {
                        val q = v2Object(it)
                        require(q.keys.all { key -> key in setOf("operation", "cursor", "id", "offset", "pixels") })
                        val operation = ClipboardHistoryQuery.Operation.entries.firstOrNull { op -> op.wire == q["operation"] }
                        ClipboardHistoryQuery(requireNotNull(operation), q["cursor"]?.let(::v2String), q["id"]?.let(::v2String),
                            q["offset"]?.let { offset -> Math.toIntExact(v2Long(offset)) },
                            q["pixels"]?.let { pixels -> Math.toIntExact(v2Long(pixels)) })
                    }, findSound = request["findSound"]?.let { MacFindInput.decode(v2Object(it)) },
                    artwork = request["artwork"]?.let {
                        val artwork = v2Object(it)
                        require(artwork.keys == setOf("pixels", "cached"))
                        MacArtworkRequest(Math.toIntExact(v2Long(artwork["pixels"])), v2List(artwork["cached"]).map(::v2String))
                    })) != null) { "invalid" }
            }
            V2RecordKind.MAC_CONTROL_REPLY -> {
                require(envelope.kind == RelayMessageKind.MAC_CONTROL_REPLY && envelope.replyTo != null) { "invalid" }
                v2Boolean(v2Object(payload["reply"])["ok"])
                val reply = RelayEnvelopeCodec.payload(envelope)
                runCatching { MacControlJson.decode(reply) }.getOrElse { MacControlJson.decode(reply, acknowledgement = true) }
            }
            else -> error("invalid")
        }
        return envelope
    }
}
