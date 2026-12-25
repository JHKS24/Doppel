package local.androidrelay.companion.notifications

import java.util.concurrent.CompletableFuture
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal class NotificationReadProof(
    private val now: () -> Long,
    private val ttlMs: Long = 2_000,
    private val timeoutMs: Long = 500,
) {
    data class Receipt(val required: Boolean, val epoch: Long, val checkedAt: Long?, val expiresAt: Long?)
    private class Query(val epoch: Long, val startedAt: Long) {
        val result = CompletableFuture<Boolean?>()
        var retired = false
    }
    private val lock = Any()
    private var required = false
    private var epoch = 0L
    private var proof: Receipt? = null
    private var failedUntil = 0L
    private var inFlight: Query? = null
    private val worker by lazy {
        ThreadPoolExecutor(1, 1, 5, TimeUnit.SECONDS, LinkedBlockingQueue<Runnable>(1),
            { work -> Thread(work, "notification-approval-read").apply { isDaemon = true } })
            .apply { allowCoreThreadTimeOut(true) }
    }

    fun require(value: Boolean) = synchronized(lock) {
        if (required != value) { required = value; invalidateLocked() }
    }
    fun invalidate() = synchronized(lock) { invalidateLocked() }
    private fun invalidateLocked() { epoch++; proof = null; failedUntil = 0; inFlight?.retired = true }
    fun capture(): Receipt = synchronized(lock) { proof ?: Receipt(required, epoch, null, null) }
    fun permitsCurrent(): Boolean = permits(capture())
    fun permits(receipt: Receipt): Boolean = synchronized(lock) {
        receipt.epoch == epoch && receipt.required == required && (!required || proof?.let { current ->
            current.epoch == epoch && current.checkedAt != null && current.expiresAt != null &&
                now() in current.checkedAt until current.expiresAt
        } == true)
    }

    fun refresh(check: () -> Boolean): Boolean {
        var start = false
        val query = synchronized(lock) {
            if (!required || permitsCurrent() && (proof?.expiresAt ?: 0) - now() >= timeoutMs) return true
            if (now() < failedUntil) return false
            inFlight?.let {
                if (it.retired || it.epoch != epoch || now() - it.startedAt !in 0 until timeoutMs) return false
                return@synchronized it
            }
            Query(epoch, now()).also { inFlight = it; start = true }
        }
        if (start) {
            try {
                worker.execute {
                    val accepted = try { check() } catch (_: Exception) { null }
                    synchronized(lock) {
                        if (!query.retired && query.epoch == epoch && required &&
                            now() - query.startedAt in 0 until timeoutMs) {
                            val checkedAt = now()
                            if (accepted == true) { proof = Receipt(true, epoch, checkedAt, checkedAt + ttlMs); failedUntil = 0 }
                            else if (accepted == false) { proof = null; failedUntil = checkedAt + ttlMs }
                        }
                        if (inFlight === query) inFlight = null
                    }
                    query.result.complete(accepted)
                }
            } catch (_: java.util.concurrent.RejectedExecutionException) {
                synchronized(lock) { query.retired = true; if (inFlight === query) inFlight = null }
                query.result.complete(false)
            }
        }
        val remaining = (timeoutMs - (now() - query.startedAt)).coerceIn(0, timeoutMs)
        try { if (remaining > 0) query.result.get(remaining, TimeUnit.MILLISECONDS) }
        catch (_: InterruptedException) { Thread.currentThread().interrupt(); retire(query) }
        catch (_: Exception) { retire(query) }
        return synchronized(lock) { query.epoch == epoch && permitsCurrent() }
    }
    private fun retire(query: Query) = synchronized(lock) {
        query.retired = true
        if (query.epoch == epoch && !permitsCurrent()) { proof = null; failedUntil = query.startedAt + ttlMs }
    }
}
