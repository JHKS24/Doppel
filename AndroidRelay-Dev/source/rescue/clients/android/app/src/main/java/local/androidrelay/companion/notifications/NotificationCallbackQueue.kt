package local.androidrelay.companion.notifications

import java.util.concurrent.Executor
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

internal class NotificationCallbackQueue(
    private val executor: Executor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "notification-callbacks").apply { isDaemon = true }
    },
) {
    private val generation = AtomicLong()
    private data class Work(val token: Long, val run: (() -> Boolean) -> Unit)
    private val pending = ArrayDeque<Work>()
    private var draining = false
    private var closed = false
    @get:Synchronized internal val pendingCount: Int get() = pending.size
    @Synchronized fun execute(work: (() -> Boolean) -> Unit): Boolean {
        if (closed) return true
        if (pending.size >= MAX_PENDING) return false
        pending.addLast(Work(generation.get(), work))
        if (!draining) {
            draining = true
            executor.execute(::drain)
        }
        return true
    }
    private fun drain() {
        while (true) {
            val next = synchronized(this) {
                if (pending.isEmpty()) { draining = false; return }
                pending.removeFirst()
            }
            val current = { generation.get() == next.token }
            try { if (current()) next.run(current) }
            catch (failure: Throwable) {
                synchronized(this) {
                    if (pending.isEmpty() || closed) draining = false else executor.execute(::drain)
                }
                throw failure
            }
        }
    }
    @Synchronized fun invalidate() { generation.incrementAndGet(); pending.clear() }
    @Synchronized fun publish(current: () -> Boolean, work: () -> Unit): Boolean {
        if (!current()) return false
        work(); return true
    }
    @Synchronized fun close() { closed = true; (executor as? ExecutorService)?.shutdown() }
    companion object { internal const val MAX_PENDING = 256 }
}
