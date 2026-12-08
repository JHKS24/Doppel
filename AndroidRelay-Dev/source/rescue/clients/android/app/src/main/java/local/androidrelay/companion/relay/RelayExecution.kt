package local.androidrelay.companion.relay

import java.util.ArrayDeque
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executor
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal object RelayExecution {
    val inbound = java.util.concurrent.Executors.newCachedThreadPool { task ->
        Thread(task, "relay-inbound").apply { isDaemon = true }
    }
    val tunnelReaders = worker("relay-tunnel-read", 8, 16)
    val gatewayReaders = java.util.concurrent.Executors.newCachedThreadPool { task ->
        Thread(task, "relay-gateway-read").apply { isDaemon = true }
    }
    val updates = java.util.concurrent.Executors.newCachedThreadPool { task -> Thread(task,"relay-self-update").apply { isDaemon=true } }
    val tunnelWriters = worker("relay-tunnel-write", 4, 16)
    val video = ScheduledThreadPoolExecutor(1) { task ->
        Thread(task, "relay-google-video").apply { isDaemon = true }
    }.apply { removeOnCancelPolicy = true }

    private fun worker(name: String, threads: Int, capacity: Int) = ThreadPoolExecutor(
        threads, threads, 60, TimeUnit.SECONDS, ArrayBlockingQueue<Runnable>(capacity),
        { task -> Thread(task, name).apply { isDaemon = true } }, ThreadPoolExecutor.AbortPolicy(),
    ).apply { allowCoreThreadTimeOut(true) }
}

internal class RelaySerialQueue(private val executor: Executor, private val capacity: Int = Int.MAX_VALUE) {
    private val pending = ArrayDeque<() -> Unit>()
    private var closed = false
    private var running = false

    @Synchronized fun submit(action: () -> Unit): Boolean {
        if (closed || pending.size >= capacity) return false
        pending.addLast(action)
        if (!running) {
            running = true
            try { executor.execute(::drain) }
            catch (_: RejectedExecutionException) { running = false; pending.clear(); return false }
        }
        return true
    }

    @Synchronized fun close() { closed = true; pending.clear() }

    private fun drain() {
        while (true) {
            val action = synchronized(this) {
                if (closed || pending.isEmpty()) { running = false; null } else pending.removeFirst()
            } ?: return
            runCatching(action)
        }
    }
}

internal enum class RelayLane {
    INPUT_CONTROL, SCREEN_AUDIO, REQUESTS_EVENTS, BULK;
    companion object {
        fun record(kind: local.androidrelay.companion.protocolv2.V2RecordKind): RelayLane = when (kind) {
            local.androidrelay.companion.protocolv2.V2RecordKind.SCREEN_DATA,
            local.androidrelay.companion.protocolv2.V2RecordKind.SCREEN_SIGNAL -> SCREEN_AUDIO
            local.androidrelay.companion.protocolv2.V2RecordKind.BULK,
            local.androidrelay.companion.protocolv2.V2RecordKind.TRANSFER_CONTROL -> BULK
            local.androidrelay.companion.protocolv2.V2RecordKind.PRODUCT_REQUEST,
            local.androidrelay.companion.protocolv2.V2RecordKind.PRODUCT_REPLY,
            local.androidrelay.companion.protocolv2.V2RecordKind.SNAPSHOT,
            local.androidrelay.companion.protocolv2.V2RecordKind.EVENT,
            local.androidrelay.companion.protocolv2.V2RecordKind.DIAGNOSTIC -> REQUESTS_EVENTS
            else -> INPUT_CONTROL
        }
    }
}

internal class RelayInboundQueues {
    private val lanes = RelayLane.entries.associateWith { RelaySerialQueue(RelayExecution.inbound) }
    private val quality = RelaySerialQueue(RelayExecution.inbound)
    private val cover = RelaySerialQueue(RelayExecution.inbound)
    fun submit(lane: RelayLane, action: () -> Unit) = lanes.getValue(lane).submit(action)
    fun submit(record: local.androidrelay.companion.protocolv2.V2OpenedRecord, action: () -> Unit): Boolean {
        val operation = if (record.kind == local.androidrelay.companion.protocolv2.V2RecordKind.SCREEN_CONTROL)
            (record.screenControl ?: local.androidrelay.companion.protocolv2.V2JSON.parse(record.plaintext))["operation"] else null
        val queue = when (operation) {
            "screenQuality" -> quality
            "guardAcquire", "guardRenew", "guardRelease" -> cover
            else -> lanes.getValue(RelayLane.record(record.kind))
        }
        return queue.submit(action)
    }
    fun close() = (lanes.values + listOf(quality, cover)).forEach { it.close() }
}

internal class RelayTargetQueues(private val executor: Executor, private val capacity: Int = Int.MAX_VALUE) {
    private class Entry(val action: (() -> Unit) -> Unit, val cancelled: () -> Unit) {
        var started = false
    }
    private val pending = mutableMapOf<String, ArrayDeque<Entry>>()
    private var closed = false
    @get:Synchronized val idle get() = pending.isEmpty()
    fun submit(key: String, action: (() -> Unit) -> Unit): Boolean = submit(key, {}, action)
    fun submit(key: String, cancelled: () -> Unit, action: (() -> Unit) -> Unit): Boolean {
        val entry = Entry(action, cancelled)
        val start = synchronized(this) {
            if (closed) return false
            val queue = pending.getOrPut(key) { ArrayDeque() }
            if (queue.size >= capacity) return false
            queue.addLast(entry)
            queue.size == 1
        }
        if (start) execute(key, entry)
        return true
    }
    private fun execute(key: String, entry: Entry) {
        executor.execute task@{
            synchronized(this) {
                if (closed) return@task
                entry.started = true
            }
            entry.action {
                val next = synchronized(this) {
                    pending[key]?.let { queue ->
                        queue.removeFirst()
                        queue.peekFirst().also { if (it == null) pending.remove(key) }
                    }
                }
                if (next != null) execute(key, next)
            }
        }
    }
    fun close() {
        val cancelled = synchronized(this) {
            closed = true
            pending.values.flatMap { it.filter { entry -> !entry.started } }.also { pending.clear() }
        }
        cancelled.forEach { runCatching(it.cancelled) }
    }
}
