package local.androidrelay.companion.adb

import java.io.Closeable

internal class RetainedShellResources : Closeable {
    private val handles = linkedSetOf<Closeable>()
    private var closed = false
    fun own(handle: Closeable) {
        val closeNow = synchronized(this) { if (closed) true else { handles.add(handle); false } }
        if (closeNow) runCatching { handle.close() }
    }
    override fun close() {
        val owned = synchronized(this) {
            if (closed) return
            closed = true; handles.toList().also { handles.clear() }
        }
        owned.forEach { runCatching { it.close() } }
    }
}
