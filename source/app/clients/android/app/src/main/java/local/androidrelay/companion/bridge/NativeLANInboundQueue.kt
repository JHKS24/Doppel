package local.androidrelay.companion.bridge

import local.androidrelay.companion.relay.RelaySerialQueue
import java.util.concurrent.Executor

internal class NativeLANInboundQueue(executor: Executor, private val maximumBytes: Int = 2 * SecureBridgeFrames.MAXIMUM_FRAME_BYTES,
    private val maximumFrames: Int = 32) {
    private val queue = RelaySerialQueue(executor)
    private val capacity = Object()
    private var bytes = 0
    private var frames = 0
    private var closed = false
    fun submit(size: Int = 0, action: () -> Unit): Boolean = admit(size, false, action)
    fun submitWaiting(size: Int, action: () -> Unit): Boolean = admit(size, true, action)
    private fun admit(size: Int, wait: Boolean, action: () -> Unit): Boolean = synchronized(capacity) {
        if (size < 0 || size > maximumBytes) return false
        val deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(15)
        while (!closed && (frames >= maximumFrames || size > maximumBytes - bytes)) {
            if (!wait) return false
            val remaining = deadline - System.nanoTime()
            if (remaining <= 0) return false
            try { java.util.concurrent.TimeUnit.NANOSECONDS.timedWait(capacity, remaining) }
            catch (_: InterruptedException) { Thread.currentThread().interrupt(); return false }
        }
        if (closed) return false
        bytes += size; frames++
        if (queue.submit {
            try { action() } finally { synchronized(capacity) {
                if (!closed) { bytes -= size; frames-- }
                capacity.notifyAll()
            } }
        }) return true
        bytes -= size; frames--; capacity.notifyAll()
        false
    }
    fun close() = synchronized(capacity) {
        closed = true; bytes = 0; frames = 0; queue.close(); capacity.notifyAll()
    }
}
