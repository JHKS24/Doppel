package local.androidrelay.companion.relay

import android.os.Looper
import android.util.Log
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal object RelaySocketCleanup {
    private val worker = RelaySocketCleanupExecutor(
        { Looper.myLooper() == Looper.getMainLooper() },
        { Log.w("RelayIndependent", it) })

    fun execute(cleanup: () -> Unit) = worker.execute(cleanup)
}

internal class RelaySocketCleanupExecutor(private val isMainThread: () -> Boolean, private val log: (String) -> Unit) {
    internal val worker = ThreadPoolExecutor(3, 3, 0, TimeUnit.MILLISECONDS, ArrayBlockingQueue<Runnable>(16),
        { task -> Thread(task, "relay-socket-cleanup").apply { isDaemon = true } },
        { task, executor ->
            if (!isMainThread()) task.run()
            else {
                do {
                    if (executor.queue.poll() != null) log("socket.cleanupDropped reason=queue_full")
                } while (!executor.queue.offer(task))
            }
        })

    fun execute(cleanup: () -> Unit) { worker.execute { runCatching(cleanup) } }
}
