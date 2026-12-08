package local.androidrelay.companion.guard

class GuardReleasePolicy {
    private var consumedSession: String? = null
    @Synchronized fun claim(state: GuardLease.Snapshot, id: String, action: String): Boolean {
        if (action !in setOf("sleep", "lock") || state.session != id ||
            state.phase != GuardLease.Phase.RELEASED || state.reason !in setOf("desktop_stop", "drag", "local_release") ||
            consumedSession == id) return false
        consumedSession = id
        return true
    }
}
