package local.androidrelay.companion.guard

internal class GuardReleaseLog {
    private var session: String? = null
    private var logged = false

    @Synchronized fun begin(id: String) {
        if (session == id) return
        session = id
        logged = false
    }

    @Synchronized fun claim(snapshot: GuardLease.Snapshot): String? {
        if (snapshot.phase != GuardLease.Phase.RELEASED || snapshot.session != session || logged) return null
        logged = true
        return snapshot.reason
    }
}
