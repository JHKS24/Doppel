package local.androidrelay.companion.sharing

import java.util.Timer
import java.util.TimerTask
import java.util.UUID

internal class PhoneMediaLeaseExpiry(private val live: () -> Boolean, private val sweep: () -> Unit,
    private val schedule: (Long, () -> Unit) -> (() -> Unit) = ::scheduleTimer,
    private val failure: () -> Unit = {}) : AutoCloseable {
    private val lock = Any()
    private var epoch = UUID.randomUUID()
    private var cancel: (() -> Unit)? = null
    private var closed = false
    fun update() {
        var retire: (() -> Unit)? = null; var failed = false
        synchronized(lock) {
            if (closed || !live()) {
                retire = cancel; cancel = null; epoch = UUID.randomUUID()
            } else if (cancel == null) {
                val captured = UUID.randomUUID(); epoch = captured
                try { cancel = schedule(10000) { tick(captured) } }
                catch (_: Exception) { closed = true; failed = true }
            }
        }
        retire?.invoke(); if (failed) failure()
    }
    private fun tick(captured: UUID) {
        val admitted = synchronized(lock) {
            if (closed || epoch != captured || cancel == null) false
            else { cancel = null; epoch = UUID.randomUUID(); true }
        }
        if (!admitted) return
        try { sweep() } finally { update() }
    }
    override fun close() {
        val retire = synchronized(lock) { closed = true; epoch = UUID.randomUUID(); cancel.also { cancel = null } }
        retire?.invoke()
    }
    companion object {
        fun scheduleTimer(delay: Long, work: () -> Unit): () -> Unit {
            val timer = Timer("phone-media-expiry", true)
            timer.schedule(object : TimerTask() { override fun run() { try { work() } finally { timer.cancel() } } }, delay)
            return { timer.cancel() }
        }
    }
}
