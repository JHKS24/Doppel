package local.androidrelay.companion.relay

internal class IndependentCloseCompletion {
    private var finished = false
    private val callbacks = mutableListOf<() -> Unit>()
    fun whenClosed(callback: () -> Unit) {
        val now = synchronized(this) { if (finished) true else { callbacks.add(callback); false } }
        if (now) callback()
    }
    fun complete() {
        val ready = synchronized(this) { if (finished) return; finished = true; callbacks.toList().also { callbacks.clear() } }
        ready.forEach { it() }
    }
}
