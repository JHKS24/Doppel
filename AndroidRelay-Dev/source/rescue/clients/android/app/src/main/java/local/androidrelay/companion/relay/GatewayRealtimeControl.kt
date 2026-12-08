package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import java.io.Closeable
import java.util.concurrent.Executor

internal class GatewayRealtimeControl(
    private val resourceID: String,
    private val live: () -> Boolean,
    private val execute: (ByteArray, (ByteArray) -> Boolean) -> Unit,
    private val onFailure: () -> Unit,
    executor: Executor = RelayExecution.tunnelWriters,
) : Closeable {
    private val queue = RelaySerialQueue(executor, 64)
    private var closed = false
    private var generation: String? = null
    private var send: ((ByteArray) -> Boolean)? = null
    private var open: (() -> Boolean)? = null
    private var queuedBytes = 0

    @Synchronized fun attach(session: String, send: (ByteArray) -> Boolean, open: () -> Boolean): Boolean {
        if (closed || generation != null || !live() || !RelayGoogleControlContract.validGeneration(session)) return false
        generation = session; this.send = send; this.open = open
        return true
    }

    fun offer(session: String, bytes: ByteArray): Boolean {
        val command = try {
            require(bytes.size in 1..MAXIMUM_FRAME_BYTES)
            V2GatewayOperation.fromMap(V2JSON.parse(bytes)).also {
                require(it.operation == V2HelperOperation.SCREENCONTROL && it.resourceID == resourceID) { "permission" }
                GatewayProtocol.validate(it)
            }
        } catch (_: Exception) { fail(); return false }
        val admitted = synchronized(this) {
            if (!current(session)) -1
            else if (queuedBytes + bytes.size > MAXIMUM_BUFFERED_BYTES) 0
            else { queuedBytes += bytes.size; 1 }
        }
        if (admitted < 0) { fail(); return false }
        if (admitted == 0) return busy(session, command)
        val accepted = queue.submit {
            try {
                check(current(session)) { "cancelled" }
                execute(bytes) { reply ->
                    reply.size in 1..MAXIMUM_FRAME_BYTES && current(session) && synchronized(this) { send?.invoke(reply) == true }
                }
            } catch (_: Exception) { fail() }
            finally { synchronized(this) { queuedBytes = (queuedBytes - bytes.size).coerceAtLeast(0) } }
        }
        if (!accepted) {
            synchronized(this) { queuedBytes = (queuedBytes - bytes.size).coerceAtLeast(0) }
            return busy(session, command)
        }
        return true
    }

    private fun busy(session: String, command: V2GatewayOperation): Boolean {
        val reply = V2JSON.encode(V2GatewayResult(requestID = command.requestID, ok = false,
            resourceID = resourceID, code = V2ErrorCode.BUSY))
        val sent = synchronized(this) { current(session) && send?.invoke(reply) == true }
        if (!sent) fail()
        return sent
    }

    @Synchronized private fun current(session: String): Boolean =
        !closed && generation == session && open?.invoke() == true && live()

    fun failed() { fail() }

    private fun fail() {
        val notify = synchronized(this) { if (closed) false else { closed = true; true } }
        queue.close()
        if (notify) onFailure()
    }

    override fun close() {
        synchronized(this) { closed = true; send = null; open = null; queuedBytes = 0 }
        queue.close()
    }

    companion object {
        const val CAPABILITY = "realtimeScreenControlV1"
        const val FORMAT = "google-c7-control-v1"
        const val LABEL = "ar-c7-control-v1"
        const val MAXIMUM_FRAME_BYTES = 4096
        const val MAXIMUM_BUFFERED_BYTES = 65536
    }
}
