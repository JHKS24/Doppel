package local.androidrelay.companion.relay

internal object ScreenSharingRevocation {
    private val resources = LinkedHashMap<Any, () -> Unit>()
    private var generation = 0L

    @Synchronized fun register(owner: Any, close: () -> Unit): Long {
        resources[owner] = close
        return generation
    }
    @Synchronized fun current(value: Long): Boolean = generation == value
    @Synchronized fun snapshot(): Long = generation
    @Synchronized fun remove(owner: Any) { resources.remove(owner) }
    fun revoke(context: android.content.Context? = null) {
        context?.let { local.androidrelay.companion.adb.RetainedUpdateHandoffStore.invalidate(it) }
        val closing = synchronized(this) {
            generation++
            resources.values.toList().also { resources.clear() }
        }
        closing.forEach { runCatching(it) }
        local.androidrelay.companion.adb.RetainedShellBrokerOwner.retireChildren()
    }
}
