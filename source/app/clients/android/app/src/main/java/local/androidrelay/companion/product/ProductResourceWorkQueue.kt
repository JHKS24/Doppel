package local.androidrelay.companion.product

import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal class ProductResourceWorkQueue(private val execute: ((() -> Unit) -> Unit)? = null) {
    enum class Kind { SAMPLE, HISTORY, FINISH, CLEAR }
    private val pending = linkedMapOf<Kind, () -> Unit>()
    private var draining = false
    private val executor by lazy {
        ThreadPoolExecutor(1, 1, 30, TimeUnit.SECONDS, ArrayBlockingQueue<Runnable>(1)) { work ->
            Thread(work, "relay-resource-history").apply { isDaemon = true }
        }.apply { allowCoreThreadTimeOut(true) }
    }
    @Synchronized fun pendingCount() = pending.size
    @Synchronized fun cancelHistory() { pending.remove(Kind.HISTORY) }
    fun submit(kind: Kind, action: () -> Unit) {
        val start = synchronized(this) {
            pending[kind] = action
            if (draining) false else { draining = true; true }
        }
        if (start) { if (execute != null) execute.invoke(::drain) else executor.execute { drain() } }
    }
    private fun drain() {
        while (true) {
            val action = synchronized(this) {
                val key = pending.keys.firstOrNull()
                if (key == null) { draining = false; null } else pending.remove(key)
            } ?: return
            runCatching { action() }
        }
    }
}

internal class ProductResourceRequestGate {
    private var generation = 0L
    @Synchronized fun next(): Long = ++generation
    @Synchronized fun accepts(token: Long) = generation == token
}
