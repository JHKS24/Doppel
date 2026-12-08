package local.androidrelay.companion.guard

import android.content.Context
import android.os.SystemClock
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

object GuardLog {
    @Volatile private var metadataTraceDeadline = 0L
    fun metadataTraceEnabled() = SystemClock.elapsedRealtime() < metadataTraceDeadline
    fun setMetadataTrace(durationMillis: Long) {
        metadataTraceDeadline = if (durationMillis <= 0) 0 else SystemClock.elapsedRealtime() + durationMillis.coerceAtMost(120_000)
    }
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "guard-incident-log").apply { isDaemon = true } }
    private val pending = ArrayDeque<Pair<Context, String>>()
    private var draining = false
    @Synchronized fun write(context: Context, event: String) {
        if (pending.size >= 256) pending.removeFirst()
        pending.addLast(context.applicationContext to "${SystemClock.elapsedRealtime()} $event\n")
        if (!draining) { draining = true; worker.execute(::drain) }
    }
    private fun drain() {
        while (true) {
            val batch = synchronized(this) {
                if (pending.isEmpty()) { draining = false; return }
                pending.toList().also { pending.clear() }
            }
            append(batch.first().first, batch.joinToString("") { it.second })
        }
    }
    private fun append(context: Context, text: String) {
        try {
            val file = File(context.filesDir, "screen-guard-events.log")
            if (file.length() > 64 * 1024) {
                val old = File(context.filesDir, "screen-guard-events.previous.log")
                old.delete(); file.renameTo(old)
            }
            file.appendText(text)
        } catch (_: Exception) { android.util.Log.w("AndroidRelay", "Screen protection event log unavailable") }
    }
    fun read(context: Context): String = try {
        worker.submit<String> {
            val file = File(context.filesDir, "screen-guard-events.log")
            if (file.exists()) file.readText().takeLast(64 * 1024) else ""
        }.get(2, TimeUnit.SECONDS)
    } catch (_: Exception) { "log_unavailable" }
}
