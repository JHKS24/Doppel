package local.androidrelay.companion.relay

import android.os.SystemClock
import local.androidrelay.companion.protocolv2.*
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal class RelayFailureBuffer(private val now: () -> Long = System::nanoTime) {
    private data class Entry(var count: Long, var at: Long)
    private val pending = linkedMapOf<Triple<V2DiagnosticCategory, V2DiagnosticEvent, Long>, Entry>()
    private val videoRing = mutableSetOf<Long>()
    private val ring = ArrayDeque<LongArray>()
    private var overwrittenCount = 0L
    private var segment = 1L
    private var restart = true
    @Synchronized fun record(category: V2DiagnosticCategory, code: Long,
                             event: V2DiagnosticEvent = V2DiagnosticEvent.FAILURE): Boolean {
        val key = Triple(category, event, code)
        val entry = pending[key]
        val time = now()
        if (entry != null) { entry.count = (entry.count + 1).coerceAtMost(1_000_000); entry.at = time }
        else if (pending.size < 32) pending[key] = Entry(1, time)
        if (event == V2DiagnosticEvent.COUNTER && videoCode(code) && !videoRing.add(code)) return false
        if (ring.size >= RING) { ring.removeFirst(); overwrittenCount++ }
        ring.addLast(longArrayOf(time / 1_000_000, code, segment, if (restart) 1 else 0))
        restart = false
        return true
    }
    @get:Synchronized val hasPending: Boolean get() = pending.isNotEmpty()
    private val flushing = AtomicBoolean()
    fun flush(limit: Int = 32, send: (V2Diagnostic) -> Boolean): Int {
        if (!flushing.compareAndSet(false, true)) return 0
        var accepted = 0
        try {
            val tickets = synchronized(this) {
                pending.entries.take(limit.coerceIn(0, 32)).map { (key, entry) ->
                    Triple(key, entry, V2Diagnostic(category = key.first, event = key.second,
                        code = key.third, count = entry.count, lane = -1, byteCount = 0,
                        lastFailureAgeSeconds = ((now() - entry.at) / 1_000_000_000).coerceIn(0, 604800)))
                }
            }
            for ((key, entry, value) in tickets) {
                if (!send(value)) break
                synchronized(this) {
                    if (pending[key] === entry) {
                        entry.count -= value.count
                        if (value.event == V2DiagnosticEvent.COUNTER) videoRing.remove(value.code)
                        if (entry.count <= 0) pending.remove(key)
                    }
                }
                accepted++
            }
            if (accepted > 0) synchronized(this) {
                videoRing.retainAll(pending.keys.mapTo(mutableSetOf()) { it.third })
            }
            return accepted
        } finally { flushing.set(false) }
    }
    @Synchronized fun ring(): List<Pair<Long, Long>> = ring.map { it[0] to it[1] }
    @Synchronized fun helperSnapshot(): JSONObject = JSONObject(encode())
        .put("currentSegment", segment - (ring.firstOrNull()?.get(2) ?: 1) + 1)
        .put("exportUtcMs", System.currentTimeMillis().toString())
    @Synchronized fun encode(): String = JSONObject().put("version", 1).put("savedAtMs", now() / 1_000_000)
        .put("overwrittenCount", overwrittenCount)
        .put("pending", JSONArray(pending.map { (key, entry) -> JSONObject().put("category", key.first.wire)
            .put("event", key.second.wire).put("code", key.third).put("count", entry.count)
            .put("atMs", entry.at / 1_000_000) }))
        .put("ring", JSONArray(ring.map { JSONArray().put(it[0]).put(it[1]) }))
        .put("ringSequence", JSONArray(ring.mapIndexed { index, row ->
            JSONArray().put(index + 1).put(row[2] - (ring.firstOrNull()?.get(2) ?: 1) + 1).put(row[3])
        })).toString()
    @Synchronized fun restore(text: String) {
        val value = JSONObject(text)
        require(value.getInt("version") == 1)
        val nowMs = now() / 1_000_000
        val shift = value.getLong("savedAtMs").takeIf { it > nowMs } ?: 0L
        val saved = value.getJSONArray("pending")
        val restored = linkedMapOf<Triple<V2DiagnosticCategory, V2DiagnosticEvent, Long>, Entry>()
        for (index in 0 until minOf(saved.length(), 32)) {
            val item = saved.getJSONObject(index)
            restored[Triple(V2DiagnosticCategory.fromWire(item.getString("category")),
                V2DiagnosticEvent.fromWire(item.getString("event")), item.getLong("code"))] =
                Entry(item.getLong("count").coerceIn(1, 1_000_000), (item.getLong("atMs") - shift) * 1_000_000)
        }
        val times = value.getJSONArray("ring")
        val markers = value.optJSONArray("ringSequence")
        val entries = (0 until times.length()).map { index ->
            val mark = markers?.getJSONArray(index)
            times.getJSONArray(index).let { longArrayOf(it.getLong(0) - shift, it.getLong(1),
                mark?.getLong(1) ?: 1, mark?.getLong(2) ?: 0) }
        }
        val restoredSegment = (entries.maxOfOrNull { it[2] } ?: 0) + 1
        val local = ring.mapIndexed { index, row ->
            longArrayOf(row[0], row[1], restoredSegment, if (index == 0) 1 else row[3])
        }
        for ((key, entry) in pending) {
            val previous = restored[key]
            if (previous != null) { previous.count = (previous.count + entry.count).coerceAtMost(1_000_000); previous.at = maxOf(previous.at, entry.at) }
            else if (restored.size < 32) restored[key] = entry
        }
        val merged = (entries + local).takeLast(RING)
        overwrittenCount += value.optLong("overwrittenCount", 0).coerceAtLeast(0) + (entries.size + local.size - RING).coerceAtLeast(0)
        segment = restoredSegment
        restart = local.isEmpty()
        pending.clear(); pending.putAll(restored)
        videoRing.addAll(pending.keys.filter { it.second == V2DiagnosticEvent.COUNTER && videoCode(it.third) }.map { it.third })
        ring.clear(); ring.addAll(merged)
    }
    private fun videoCode(code: Long) = code in VideoFlowEvent.STALE_START.code..VideoFlowEvent.SYNC_MERGED.code
    companion object { const val RING = 256 }
}

internal class RelayFailureStore(private val file: File, private val schedule: (Long, Runnable) -> Unit) {
    private val queued = AtomicBoolean()
    fun load(into: RelayFailureBuffer) { runCatching { if (file.isFile) into.restore(file.readText()) } }
    fun save(snapshot: () -> String) {
        if (!queued.compareAndSet(false, true)) return
        try { schedule(5_000, Runnable { queued.set(false); write(snapshot) }) } catch (_: Exception) { queued.set(false) }
    }
    private fun write(snapshot: () -> String) {
        val temporary = File(file.parentFile, file.name + ".tmp")
        try {
            val bytes = snapshot().toByteArray()
            FileOutputStream(temporary).use { it.write(bytes); it.fd.sync() }
            check(temporary.renameTo(file))
        } catch (_: Exception) { runCatching { temporary.delete() } }
    }
}

internal class FailureEpisodes(private val now: () -> Long) {
    private val last = HashMap<Long, Long>()
    @Synchronized fun event(code: Long): V2DiagnosticEvent {
        val time = now()
        val previous = last.put(code, time)
        return if (previous != null && time - previous < GAP_MILLISECONDS) V2DiagnosticEvent.RETRY else V2DiagnosticEvent.FAILURE
    }
    companion object { const val GAP_MILLISECONDS = 90_000L }
}

internal enum class NativeLANFailure(val code: Long) {
    MEDIA_CAPACITY_TIMEOUT(953_000_001L), SOCKET_WRITE_TIMEOUT(953_000_002L),
    C2_ENDPOINT_ERROR(953_000_003L), PHYSICAL_CAPACITY_REJECTED(953_000_004L),
    PARTIAL_FRAME_TIMEOUT(953_000_005L), HANDSHAKE_TIMEOUT(953_000_006L),
    SOCKET_IO(953_000_007L), EGRESS_TIMEOUT(953_000_008L),
    EGRESS_OVERFLOW(953_000_009L), EGRESS_ENCODING_OR_ADMISSION(953_000_010L),
    PEER_EOF(953_000_011L), AUTHORITY_CLOSED(953_000_012L),
    FACTORY_STOP(953_000_013L), LISTENER_CLOSED(953_000_014L)
}

internal enum class ClipboardApplyFailure(val code: Long) {
    NATIVE_HELPER_WRITE_FAILED(957_000_001L), APP_READBACK_UNAVAILABLE(957_000_002L),
    APP_READBACK_MISMATCH(957_000_003L), DEVICE_LOCKED_AT_FAILURE(957_000_004L)
}

internal enum class VideoFlowEvent(val code: Long) {
    STALE_START(954_000_016), REFUSED(954_000_017), DEPENDENCY(954_000_018),
    CUT(954_000_019), SYNC_SENT(954_000_020), SYNC_MERGED(954_000_021)
}

internal enum class DoppPhoneFailure(val code: Long) {
    STORE(961_000_001L),
    ALARM(961_000_002L),
    LOAD(961_000_003L),
    NOTIFY(961_000_004L),
    ACTION(961_000_005L),
    CANCEL(961_000_006L);

    fun record(): DoppPhoneFailure {
        RelayFailureDiagnostics.dopp(this)
        return this
    }

    inline fun <T> attempt(action: () -> T): Result<T> = runCatching(action).onFailure {
        if (it !is java.util.concurrent.CancellationException) record()
    }
}

internal object RelayFailureDiagnostics {
    fun dopp(failure: DoppPhoneFailure) {
        buffer.record(V2DiagnosticCategory.BRIDGE, failure.code)
        changed()
    }

    enum class Lifecycle(val event: V2DiagnosticEvent = V2DiagnosticEvent.COUNTER) { SERVICE_CREATED, SERVICE_STOPPED, EXPLICIT_RETRY, NETWORK_CHANGED,
        NETWORK_UNAVAILABLE, VALIDATION_RETAINED, PEER_ABSENT, CONFIGURATION_CHANGED, SCREEN_ON, SESSION_READY,
        HELPER_RELOAD_FAILED(V2DiagnosticEvent.FAILURE) }
    private val buffer = RelayFailureBuffer(SystemClock::elapsedRealtimeNanos)
    private val episodes = FailureEpisodes(SystemClock::elapsedRealtime)
    @Volatile private var store: RelayFailureStore? = null
    private val reasons = listOf("peer_timeout", "socket_closed", "socket_failure", "socket_timeout",
        "session_closed", "authority_replaced", "session_busy", "session_unavailable", "invalid_frame",
        "authentication", "secure_send_failed", "reply_send_failed", "bulk_route_lost", "peer_unavailable",
        "egress_timeout", "egress_overflow", "frame_overflow", "relay_idle_timeout", "relay_keepalive_send",
        "handshake_timeout", "rekey_required", "invalid_peer_event", "network_failure", "relay_not_found", "worker_failed",
        "inbound_overflow", "call_event_overflow", "handshake_unanswered")
    internal fun connectionCode(reason: String): Long = 940_000_000L + reasons.indexOf(reason) + 1
    internal fun lifecycleCode(value: Lifecycle): Long = 960_000_001L + value.ordinal
    @Synchronized fun install(directory: File) {
        if (store != null) return
        val writer = Executors.newSingleThreadScheduledExecutor { task ->
            Thread(task, "relay-diagnostics-store").apply { isDaemon = true }
        }
        store = RelayFailureStore(File(directory, FILE)) { delay, task ->
            writer.schedule(task, delay, TimeUnit.MILLISECONDS)
        }.also { it.load(buffer) }
    }
    private val nativeSignal = RelayDiagnosticSignal()
    val hasPending: Boolean get() = buffer.hasPending
    fun addNativeListener(listener: () -> Unit) { nativeSignal.add(listener) }
    fun removeNativeListener(listener: () -> Unit) { nativeSignal.remove(listener) }
    private fun changed(wake: Boolean = true) {
        store?.save(buffer::encode)
        if (wake) nativeSignal.emit()
    }
    fun clipboardApply(reason: ClipboardApplyFailure) {
        buffer.record(V2DiagnosticCategory.BRIDGE, reason.code); changed()
    }
    fun clipboardReadback(reason: ClipboardApplyFailure, locked: Boolean?) {
        clipboardApply(reason)
        if (locked == true) clipboardApply(ClipboardApplyFailure.DEVICE_LOCKED_AT_FAILURE)
    }
    fun connection(reason: String) {
        val code = connectionCode(reason)
        buffer.record(V2DiagnosticCategory.TRANSPORT, code, episodes.event(code)); changed()
    }
    fun helperExchange(failure: local.androidrelay.companion.helper.HelperExchangeFailure) {
        buffer.record(V2DiagnosticCategory.BRIDGE, failure.code); changed()
    }
    fun lifecycle(value: Lifecycle) {
        buffer.record(V2DiagnosticCategory.LIFECYCLE, lifecycleCode(value), value.event); changed()
    }
    fun receive(stage: Int, origin: Int, state: Int, error: Exception) {
        val detail = V2ErrorCode.entries.firstOrNull { it.wire == error.message }?.ordinal?.plus(1) ?: 0
        buffer.record(V2DiagnosticCategory.FORMAT, 930_000_000L + stage.coerceIn(0, 10) * 100_000L +
            origin.coerceIn(0, 3) * 10_000L + (state.coerceIn(-1, 5) + 1) * 1_000L + detail)
        changed()
    }
    fun update(kind: Int) {
        if(kind !in 1..8) return
        buffer.record(V2DiagnosticCategory.BRIDGE,955_000_000L+kind, event = if(kind==8) V2DiagnosticEvent.COUNTER else V2DiagnosticEvent.FAILURE);changed()
    }
    fun shellBroker(kind: Int) {
        if (kind !in 1..3) return
        buffer.record(V2DiagnosticCategory.BRIDGE, 952_000_000L + kind, event = V2DiagnosticEvent.COUNTER)
        changed()
    }
    fun shellEnd(reason: Int) {
        if (reason !in 1..8) return
        buffer.record(V2DiagnosticCategory.BRIDGE, 956_000_100L + reason)
        changed()
    }
    fun shellRecovery(stage: Int, reason: Int) {
        if (stage !in 1..7 || reason !in 0..9) return
        buffer.record(V2DiagnosticCategory.BRIDGE, 955_000_000L + stage * 10L + reason,
            event = if (reason in 0..1) V2DiagnosticEvent.COUNTER else V2DiagnosticEvent.FAILURE)
        changed()
    }
    fun nativeLAN(reason: NativeLANFailure) {
        buffer.record(V2DiagnosticCategory.BRIDGE, reason.code, episodes.event(reason.code)); changed()
    }
    fun capture(reason: GatewayCaptureTermination) {
        buffer.record(V2DiagnosticCategory.BRIDGE, reason.code, reason.event)
        changed()
    }
    fun video(event: VideoFlowEvent) {
        changed(buffer.record(V2DiagnosticCategory.BRIDGE, event.code, V2DiagnosticEvent.COUNTER))
    }
    fun flushNative(ready: Boolean, capabilities: Collection<String>, send: (V2Diagnostic) -> Boolean): Int {
        val accepted = RelayNativeDiagnosticDelivery.flush(buffer, ready, capabilities, send)
        if (accepted > 0) store?.save(buffer::encode)
        return accepted
    }
    fun gateway(stage: Int, kind: String) {
        buffer.record(V2DiagnosticCategory.BRIDGE,
            950_000_000L + stage.coerceIn(0, 9) * 10L + listOf("timeout", "permission", "io", "unavailable").indexOf(kind) + 1)
        changed()
    }
    fun messageProvider(stage: local.androidrelay.companion.messages.MessageProviderDiagnostics.Stage,
                        failure: local.androidrelay.companion.messages.MessageProviderDiagnostics.Failure) {
        buffer.record(V2DiagnosticCategory.BRIDGE,
            local.androidrelay.companion.messages.MessageProviderDiagnostics.code(stage, failure))
        changed()
    }
    fun flush(client: RelayWebSocketClient) {
        if (!client.isReady || "typedDiagnostics" !in (client.session?.channel?.negotiatedCapabilities ?: emptyList())) return
        if (buffer.flush { client.sendV2(it, V2RecordKind.DIAGNOSTIC) } > 0) store?.save(buffer::encode)
    }
    fun helperSnapshot(): JSONObject = buffer.helperSnapshot()
    private const val FILE = "relay-diagnostics-v1.json"
}

internal object RelayNativeDiagnosticDelivery {
    fun flush(buffer: RelayFailureBuffer, ready: Boolean, capabilities: Collection<String>,
              send: (V2Diagnostic) -> Boolean): Int {
        if (!ready || "typedDiagnostics" !in capabilities) return 0
        return buffer.flush(limit = 4, send = send)
    }
}
