package local.androidrelay.companion.relay

import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

internal object RelayPeerCleanup {
    private val pending = AtomicInteger()
    private val worker = Executors.newSingleThreadExecutor { task ->
        Thread(task, "relay-peer-cleanup").apply { isDaemon = true }
    }
    val isIdle: Boolean get() = pending.get() == 0
    fun execute(cleanup: () -> Unit) {
        pending.incrementAndGet()
        worker.execute { try { runCatching(cleanup) } finally { pending.decrementAndGet() } }
    }
}
