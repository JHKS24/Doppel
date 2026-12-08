package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import org.json.JSONObject

internal class GatewayRealtimeScreen(command: V2GatewayOperation) {
    val token = command.parameters["captureToken"] as String
    private val parameters = command.parameters.toMap()
    private var session: String? = null
    private var closed = false
    @Synchronized fun authorize(value: JSONObject) {
        check(!closed) { "cancelled" }
        val profile = V2JSON.parse(value.toString().toByteArray(Charsets.UTF_8))
        val id = profile["session"] as? String ?: error("invalid")
        require(profile["format"] == RelayGoogleScreenSender.FORMAT) { "invalid" }
        if (profile["type"] == "offer") {
            require(profile["token"] == token && v2Long(profile["maxSize"]) == v2Long(parameters["maxSize"]) &&
                v2Long(profile["fps"]) == v2Long(parameters["maxFps"]) && v2Long(profile["bitrate"]) == v2Long(parameters["bitRate"]) &&
                profile["codec"] == parameters["codec"]) { "permission" }
            require(session == null || session == id) { "permission" }
            val sdp = profile["sdp"] as? String ?: error("invalid")
            require(sdp.toByteArray(Charsets.UTF_8).size in 1..65536) { "size" }
            session = id
        } else require(session == id) { "permission" }
    }
    @Synchronized fun close() { closed = true }
}
