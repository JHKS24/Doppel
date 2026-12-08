package local.androidrelay.companion.clipboard

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

internal class ReadOnlyHelperCapability<K>(
    private val probe: (K) -> Boolean,
    private val changed: () -> Unit,
    private val failed: (Exception) -> Unit,
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
    private val ttl: Long = 2000,
    private val timeout: Long = 500
) {
    private class Ticket<K>(val key: K, val epoch: Long, val started: Long) {
        val done = CountDownLatch(1)
        @Volatile var available = false
        @Volatile var error: Exception? = null
    }
    private val lock = Any()
    private var epoch = 0L
    private var key: K? = null
    private var cached = false
    private var expires = 0L
    private var running: Ticket<K>? = null
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "helper-capability").apply { isDaemon = true } }
    private val timer = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "helper-capability-deadline").apply { isDaemon = true } }
    fun invalidate() = synchronized(lock) { epoch++; key = null; cached = false; expires = 0 }
    fun available(requested: K): Boolean {
        synchronized(lock) {
            if (key != requested) { epoch++; key = requested; cached = false; expires = 0 }
            if (now() < expires) return cached
            launch(requested)
            return false
        }
    }
    fun fresh(requested: K): Boolean {
        val ticket = synchronized(lock) {
            if (key != requested) { epoch++; key = requested; cached = false; expires = 0 }
            launch(requested) ?: running?.takeIf { it.key == requested && it.epoch == epoch }
                ?: throw IllegalStateException("busy")
        }
        if (!ticket.done.await(timeout, TimeUnit.MILLISECONDS)) {
            expire(ticket)
            throw java.util.concurrent.TimeoutException("timeout")
        }
        ticket.error?.let { throw it }
        synchronized(lock) { check(ticket.key == key && ticket.epoch == epoch) { "cancelled" } }
        return ticket.available
    }
    private fun launch(requested: K): Ticket<K>? {
        if (running != null) return null
        val ticket = Ticket(requested, epoch, now()).also { running = it }
        val deadline = timer.schedule({ expire(ticket) }, timeout, TimeUnit.MILLISECONDS)
        worker.execute {
            var result = false
            var error: Exception? = null
            try { result = probe(requested) } catch (failure: Exception) { error = failure }
            if (now() - ticket.started >= timeout) expire(ticket)
            val published = synchronized(lock) {
                var publish = false
                if (ticket.done.count > 0) {
                    ticket.available = result; ticket.error = error
                    if (ticket.epoch == epoch && key == requested) { cached = result; expires = now() + ttl }
                    ticket.done.countDown()
                    publish = true
                }
                if (running === ticket) running = null
                publish
            }
            deadline.cancel(false)
            if (published) { error?.let(failed); changed() }
        }
        return ticket
    }
    private fun expire(ticket: Ticket<K>) {
        val expired = synchronized(lock) {
            if (running === ticket && ticket.done.count > 0) {
                ticket.error = java.util.concurrent.TimeoutException("timeout")
                if (ticket.epoch == epoch && key == ticket.key) { cached = false; expires = now() + ttl }
                ticket.done.countDown()
                true
            } else false
        }
        if (expired) { failed(checkNotNull(ticket.error)); changed() }
    }
}
