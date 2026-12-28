package local.androidrelay.companion.guard

internal class GuardFirstRead {
    private var done = false
    @Synchronized fun once(read: () -> Unit) {
        if (done) return
        done = true
        read()
    }
}

internal class GuardDirectRelease(private val load: () -> String?, private val save: (String?) -> Unit) {
    fun begin() { if (load() != null) save(null) }

    fun ended(session: String, reason: String) {
        if (reason in reasons && session.isNotEmpty()) save("$session $reason")
    }

    fun recall(lease: GuardLease) {
        val saved = load()?.split(' ')?.takeIf { it.size == 2 && it[0].isNotEmpty() && it[1] in reasons } ?: return
        lease.recall(saved[0], saved[1])
    }

    private companion object {
        val reasons = setOf("drag", "local_release", "disabled", "locked")
    }
}
