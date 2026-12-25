package local.androidrelay.companion.notifications

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal class NotificationRetentionWorker(
    private val executor: ThreadPoolExecutor = ThreadPoolExecutor(1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(32),
        { task -> Thread(task, "notification-retention").apply { isDaemon = true } }, ThreadPoolExecutor.AbortPolicy()),
) : Executor {
    private val lock = Any()
    private var recovery: (() -> Unit)? = null

    override fun execute(command: Runnable) {
        executor.execute { try { command.run() } finally { capacityAvailable() } }
    }

    fun post(command: Runnable, recover: () -> Unit): Boolean {
        try { execute(command); return true }
        catch (_: RejectedExecutionException) {
            synchronized(lock) { recovery = recover }
            capacityAvailable()
            return false
        }
    }

    private fun capacityAvailable() {
        val callback = synchronized(lock) {
            if (executor.queue.remainingCapacity() == 0) null
            else recovery.also { recovery = null }
        }
        callback?.invoke()
    }
}
