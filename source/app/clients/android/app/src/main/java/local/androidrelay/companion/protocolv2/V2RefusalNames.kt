package local.androidrelay.companion.protocolv2

internal object V2RefusalNames {
    private val names = setOf(V2ErrorCode.EMERGENCY_UNSUPPORTED, V2ErrorCode.CALL_IN_PROGRESS, V2ErrorCode.INVALID_NUMBER,
        V2ErrorCode.SIM, V2ErrorCode.STALE_ACTION, V2ErrorCode.UNSUPPORTED, V2ErrorCode.IDENTITY, V2ErrorCode.STORAGE,
        V2ErrorCode.CLIPBOARD_STORAGE_FAILED, V2ErrorCode.CLIPBOARD_WRITE_UNVERIFIED)

    fun readable(code: V2ErrorCode, capabilities: Collection<String>): V2ErrorCode =
        if (code in names && V2Capabilities.REFUSAL_NAMES !in capabilities) V2ErrorCode.UNAVAILABLE else code

    fun readable(reply: V2ProductReply, capabilities: Collection<String>): V2ProductReply {
        val code = reply.code ?: return reply
        val known = readable(code, capabilities)
        return if (known == code) reply else reply.copy(code = known)
    }

    fun shared(message: String?): V2ErrorCode =
        V2ErrorCode.entries.firstOrNull { it.wire == message && it !in names } ?: V2ErrorCode.UNAVAILABLE
}
