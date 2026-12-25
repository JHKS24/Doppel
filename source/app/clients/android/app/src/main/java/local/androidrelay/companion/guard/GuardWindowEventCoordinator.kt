package local.androidrelay.companion.guard

internal class GuardWindowEventCoordinator {
    private val securityWindows = mutableSetOf<Int>()
    fun observedWindow(windowId: Int, security: Boolean) {
        if (windowId < 0) return
        if (security) securityWindows.add(windowId) else securityWindows.remove(windowId)
    }
    fun hasSecurityWindow(visibleWindowIds: () -> Set<Int>?): Boolean {
        if (securityWindows.isEmpty()) return false
        visibleWindowIds()?.let { securityWindows.retainAll(it) }
        return securityWindows.isNotEmpty()
    }
    data class Event(val session: String, val windowId: Int, val release: Boolean,
        val embeddedCandidate: Boolean = false, val canAwaitPanel: Boolean = false,
        val canAwaitVolume: Boolean = false, val securityWindow: Boolean = false)
    sealed interface Decision {
        data object Keep : Decision
        data class Release(val session: String) : Decision
    }
    fun evaluate(session: String, securityWindow: Boolean, releaseCandidate: Boolean, metadata: () -> Event): Decision =
        if (securityWindow) Decision.Release(session) else if (!releaseCandidate) Decision.Keep else onEvent(metadata())
    fun onEvent(event: Event): Decision =
        if (event.securityWindow || event.release && !event.embeddedCandidate && !event.canAwaitPanel && !event.canAwaitVolume)
            Decision.Release(event.session) else Decision.Keep
}
