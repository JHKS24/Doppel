package local.androidrelay.companion.relay

import java.util.concurrent.CopyOnWriteArraySet

internal class RelayDiagnosticSignal {
    private val listeners = CopyOnWriteArraySet<() -> Unit>()
    fun add(listener: () -> Unit) { listeners.add(listener) }
    fun remove(listener: () -> Unit) { listeners.remove(listener) }
    fun emit() { listeners.forEach { listener -> runCatching { listener() } } }
}
