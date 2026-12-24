package local.androidrelay.companion.bridge

import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.relay.RelaySecureChannel

internal class RemoteResumeEndpoint(private val channel: RelaySecureChannel, private val resume: () -> Boolean) : AutoCloseable {
    fun authenticationDeadline(deadlineNanos: Long) = channel.limitHandshakeDeadline(deadlineNanos)
    @Volatile var consumed = false
        private set
    private var watching = false
    @Synchronized fun start(): List<ByteArray> = channel.start()
    @Synchronized fun receive(frame: ByteArray): List<ByteArray> {
        check(!consumed) { "closed" }
        val result = channel.receive(frame)
        val reply = result.outbound.toMutableList()
        val record = result.record ?: return reply
        if (record.kind == V2RecordKind.PING || record.kind == V2RecordKind.PONG) return reply
        if (record.kind == V2RecordKind.PEER_SIGNAL && HOLD_CAPABILITY in channel.negotiatedCapabilities &&
            V2JSON.parse(record.plaintext) == mapOf("type" to "observePhoneHold")) {
            watching = true
            return reply
        }
        val request = record.message as? V2ProductRequest
        consumed = true
        if (request != null) {
            val accepted = request.action == ACTION && request.parameters.isEmpty() &&
                CAPABILITY in channel.negotiatedCapabilities && resume()
            reply.add(channel.seal(V2JSON.encode(V2ProductReply(requestID = request.requestID, ok = accepted,
                result = if (accepted) mapOf("accepted" to true) else null,
                code = if (accepted) null else V2ErrorCode.PERMISSION)), V2RecordKind.PRODUCT_REPLY))
        }
        return reply
    }
    val authenticated: Boolean get() = channel.authenticatedSessionID != null
    @get:Synchronized val observingHold: Boolean get() = watching && !consumed && channel.authenticatedSessionID != null &&
        HOLD_CAPABILITY in channel.negotiatedCapabilities
    @Synchronized fun phoneResumed(connected: Boolean): List<ByteArray> {
        if (!connected || !observingHold) return emptyList()
        consumed = true
        return listOf(channel.seal("""{"type":"phoneResumed"}""".toByteArray(Charsets.UTF_8), V2RecordKind.PEER_SIGNAL))
    }
    @Synchronized override fun close() = channel.close()
    companion object {
        fun capabilities(allowResume: Boolean): List<String> = (listOf(V2Capabilities.SECURE, HOLD_CAPABILITY) + if (allowResume) listOf(CAPABILITY) else emptyList()).sorted()
        const val ACTION = "resumeSharing"; const val CAPABILITY = "remoteResumeV1"; const val HOLD_CAPABILITY = "phoneHoldV1" }
}
