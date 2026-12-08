package local.androidrelay.companion.guard

import java.io.Closeable
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicReference

internal class GuardCallState(
    private val permitted: () -> Boolean,
    private val inCall: () -> Boolean,
    private val interrupted: (String) -> Unit,
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
) : Closeable {
    private data class Snapshot(val reason: String?, val pendingUntil: Long = Long.MAX_VALUE)
    private class Query(val snapshot: Snapshot, val generation: Long) {
        val result = CompletableFuture<String?>()
        var started = false
        var again = false
    }
    private val cached = AtomicReference(Snapshot("call_state_unavailable"))
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "screen-guard-telecom").apply { isDaemon = true } }
    private val scheduling = Any()
    private var pending: Query? = null
    private var generation = 0L
    private var closed = false

    fun refresh(): String? {
        val query = request(event = false)
        return try { query.result.get(1000, TimeUnit.MILLISECONDS) }
        catch (_: TimeoutException) { expire(query) }
        catch (_: InterruptedException) { Thread.currentThread().interrupt(); expire(query) }
    }
    fun changed(): CompletableFuture<String?> = request(event = true).result

    fun <T> refreshAndRun(dispatch: (() -> Unit) -> Unit, action: () -> T): T {
        var query = request(event = false)
        val result = CompletableFuture<T>()
        while (true) {
            val reply = try { query.result.get(1000, TimeUnit.MILLISECONDS) }
                catch (_: TimeoutException) { expire(query) }
                catch (_: InterruptedException) { Thread.currentThread().interrupt(); expire(query) }
            reply?.let { error(it) }
            val waiting = CompletableFuture<Query?>()
            dispatch {
                try {
                    synchronized(scheduling) {
                        check(!closed && query.generation == generation) { "call_state_unavailable" }
                        val next = pending
                        if (next == null) {
                            reason(admission = true)?.let { error(it) }
                            result.complete(action())
                        }
                        waiting.complete(next)
                    }
                } catch (error: Exception) {
                    result.completeExceptionally(error)
                    waiting.complete(null)
                }
            }
            query = waiting.get() ?: return result.get()
        }
    }

    private fun request(event: Boolean): Query = synchronized(scheduling) {
        if (closed) return@synchronized Query(cached.get(), generation).also { it.result.complete("call_state_unavailable") }
        pending?.let {
            if (event && it.started) it.again = true
            return@synchronized it
        }
        val query = Query(Snapshot(cached.get().reason, now() + 1000), generation)
        cached.set(query.snapshot)
        pending = query
        worker.execute { run(query) }
        query
    }
    private fun run(query: Query) {
            val valid = synchronized(scheduling) {
                query.started = true
                !closed && query.generation == generation && cached.get() === query.snapshot && now() < query.snapshot.pendingUntil
            }
            val reply = if (valid) try { GuardCallSafety.reason(permitted(), inCall) }
                catch (_: SecurityException) { "phone_permission_revoked" }
                catch (_: Exception) { "call_state_unavailable" }
                else "call_state_unavailable"
            var notify = false
            var followup: Query? = null
            val result = synchronized(scheduling) {
                val answer = if (now() >= query.snapshot.pendingUntil) "call_state_unavailable" else reply
                val current = !closed && query.generation == generation && cached.get() === query.snapshot
                if (current && answer == null && query.again) {
                    followup = Query(Snapshot(null, now() + 1000), generation)
                    pending = followup
                    cached.set(followup!!.snapshot)
                    null
                } else {
                    cached.compareAndSet(query.snapshot, Snapshot(answer))
                    if (pending === query) pending = null
                    notify = !closed && query.generation == generation
                    cached.get().reason
                }
            }
            try { if (notify) result?.let(interrupted) }
            finally {
                query.result.complete(result)
                followup?.let { next -> synchronized(scheduling) {
                    if (!closed) worker.execute { run(next) }
                } }
            }
    }
    private fun expire(query: Query): String {
        cached.compareAndSet(query.snapshot, Snapshot("call_state_unavailable"))
        return "call_state_unavailable"
    }
    fun reason(admission: Boolean = false): String? {
        val value = cached.get()
        val failure = when {
            !permitted() -> "phone_permission_revoked"
            now() >= value.pendingUntil -> "call_state_unavailable"
            else -> return value.reason ?: if (admission && value.pendingUntil != Long.MAX_VALUE) "call_state_unavailable" else null
        }
        cached.compareAndSet(value, Snapshot(failure))
        return failure
    }
    fun clear() = synchronized(scheduling) {
        generation++
        cached.set(Snapshot("call_state_unavailable"))
        pending?.let { it.again = false; it.result.complete("call_state_unavailable") }
    }
    override fun close() {
        synchronized(scheduling) { closed = true; clear() }
        worker.shutdownNow()
    }
}
