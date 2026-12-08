package local.androidrelay.companion.relay

internal class RelayGenerationResources {
    private var generation: Any? = null
    private var close: (() -> Unit)? = null
    fun install(owner: Any, release: () -> Unit) {
        val previous = synchronized(this) { val old = close; generation = owner; close = release; old }
        previous?.invoke()
    }
    fun retire(owner: Any? = null): Boolean {
        val release = synchronized(this) {
            if (owner != null && generation !== owner) return false
            val old = close; generation = null; close = null; old
        }
        release?.invoke(); return release != null
    }
}
