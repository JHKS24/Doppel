package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.V2ErrorCode

internal object RelayReceiveFailureDiagnostic {
    fun line(stage: Int, origin: Int, state: Int, error: Exception): String {
        val code = V2ErrorCode.entries.firstOrNull { it.wire == error.message }
            ?: if (error.message == "closed") V2ErrorCode.HANDSHAKE_REQUIRED else V2ErrorCode.INVALID
        return "receive.failed.stage=${stage.coerceIn(0, 10)}.code=${code.wire}.origin=${origin.coerceIn(0, 3)}.state=${state.coerceIn(-1, 5)}"
    }
}
