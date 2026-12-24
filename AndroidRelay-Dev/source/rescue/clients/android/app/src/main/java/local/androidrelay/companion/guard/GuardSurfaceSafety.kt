package local.androidrelay.companion.guard

internal class GuardSurfaceSafety(private val release: (String, String) -> Unit) {
    fun invalidated(session: String) { release("display_changed", session) }
    fun configurationChanged(session: String, refresh: () -> Boolean) {
        if (!runCatching(refresh).getOrDefault(false)) invalidated(session)
    }
}
