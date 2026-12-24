package local.androidrelay.companion.relay

internal class SurfaceReleaseBarrier<K> {
    private val retiring = mutableMapOf<K, Int>()
    private val waiting = mutableMapOf<K, () -> Unit>()
    @Synchronized fun begin(key: K) { retiring[key] = (retiring[key] ?: 0) + 1 }
    fun after(key: K, action: () -> Unit) {
        val run = synchronized(this) { if (key in retiring) { waiting[key] = action; false } else true }
        if (run) action()
    }
    fun released(key: K) {
        val action = synchronized(this) {
            val count = retiring[key] ?: return
            if (count > 1) { retiring[key] = count - 1; null }
            else { retiring.remove(key); waiting.remove(key) }
        }
        action?.invoke()
    }
}
