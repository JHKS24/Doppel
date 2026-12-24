package local.androidrelay.companion.notifications

import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.FutureTask
import java.util.concurrent.atomic.AtomicLong

internal class NotificationCallbackQueue(
    private val executor: Executor = worker,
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
    fun <T> read(work: () -> T): T = FutureTask { runCatching(work) }.also(executor::execute).get().getOrThrow()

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
                    if (pending.isEmpty()) draining = false else executor.execute(::drain)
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
    @Synchronized fun close() { closed = true }
    companion object {
        private val worker = Executors.newSingleThreadExecutor { task ->
            Thread(task, "notification-callbacks").apply { isDaemon = true }
        }
        internal const val MAX_PENDING = 256
    }
}
