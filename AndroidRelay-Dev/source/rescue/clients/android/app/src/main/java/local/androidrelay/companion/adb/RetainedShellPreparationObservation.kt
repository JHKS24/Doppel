package local.androidrelay.companion.adb

import java.io.Closeable

internal class RetainedShellPreparationObservation(private var callback: (() -> Unit)?) : Closeable {
    private var admitted: RetainedShellBinding? = null
    private var closed = false
    @Synchronized fun admit(scope: RetainedShellBinding?) {
        if (!closed) admitted = scope
    }
    fun ready(scope: RetainedShellBinding?, alive: Boolean) {
        val current = synchronized(this) {
            if (closed || !alive || admitted == null || admitted != scope) return
            callback.also { callback = null }
        }
        current?.invoke()
    }
    @Synchronized override fun close() { closed = true; admitted = null; callback = null }
}
