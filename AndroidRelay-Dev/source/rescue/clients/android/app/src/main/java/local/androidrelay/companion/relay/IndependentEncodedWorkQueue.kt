package local.androidrelay.companion.relay

import java.util.concurrent.RejectedExecutionException

internal class IndependentEncodedWorkQueue(private val execute: (() -> Unit) -> Unit) {
    private val lock = Any()
    private var closing = false; private var records = 0; private var bytes = 0; private var recoveryScheduled = false
    val isClosed get() = synchronized(lock) { closing }
    val pendingBytes get() = synchronized(lock) { bytes }
    fun offer(size: Int, payload: () -> Unit, recover: () -> Unit): Boolean = synchronized(lock) {
        if (closing) return false
        if (size !in 1..32768) return false
        if (records >= 256 || bytes + size > IndependentH264.MAX_FRAME + 65536) {
            if (!recoveryScheduled) {
                recoveryScheduled = true
                try { execute {
                    val run = synchronized(lock) { recoveryScheduled = false; !closing }
                    if (run) recover()
                } } catch (_: RejectedExecutionException) { recoveryScheduled = false; return false }
            }
            return true
        }
        records++; bytes += size
        try { execute {
            try { if (!isClosed) payload() }
            finally { synchronized(lock) { records--; bytes -= size } }
        }; true } catch (_: RejectedExecutionException) { records--; bytes -= size; false }
    }
    fun retire() { synchronized(lock) { closing = true } }
    fun close(cleanup: () -> Unit) = synchronized(lock) {
        if (closing) return
        closing = true
        try { execute(cleanup) } catch (_: RejectedExecutionException) {  }
    }
}
