package local.androidrelay.companion.product

import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal class SignalGroup(
    private val gap: Long,
    private val later: (Long, () -> Unit) -> Unit = { delay, work -> timer.schedule(work, delay, TimeUnit.MILLISECONDS) },
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
    private val fire: () -> Unit,
) {
    private var fired: Long? = null
    private var due: Long? = null

    fun within(delay: Long) {
        val time = now()
        val at = synchronized(this) {
            val next = maxOf(time + delay, fired?.plus(gap) ?: time)
            if (due?.let { it <= next } == true) return
            due = next
            next
        }
        if (at <= time) run(at) else later(at - time) { run(at) }
    }

    private fun run(at: Long) {
        synchronized(this) {
            if (due != at) return
            due = null
            fired = now()
        }
        fire()
    }

    private companion object {
        val timer = ScheduledThreadPoolExecutor(1) { Thread(it, "outgoing-signals").apply { isDaemon = true } }.apply {
            setKeepAliveTime(10, TimeUnit.SECONDS)
            allowCoreThreadTimeOut(true)
        }
    }
}
