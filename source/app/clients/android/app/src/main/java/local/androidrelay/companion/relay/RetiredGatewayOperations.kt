package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.V2ErrorCode
import local.androidrelay.companion.protocolv2.V2GatewayResult
import java.util.UUID

internal object RetiredGatewayOperations {
    private val operations = setOf("webcamStart", "webcamStop", "webcamQuality")

    fun reject(value: Map<String, Any?>, reply: (V2GatewayResult) -> Boolean): Boolean {
        if (value["operation"] !in operations) return false
        val id = value["requestID"] as? String ?: return true
        if (!runCatching { UUID.fromString(id).toString() == id }.getOrDefault(false)) return true
        val code = if (value["type"] == "gatewayOperation") V2ErrorCode.CAPABILITY_REQUIRED else V2ErrorCode.INVALID
        reply(V2GatewayResult(requestID = id, ok = false, code = code))
        return true
    }
}
