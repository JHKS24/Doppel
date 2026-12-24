package local.androidrelay.companion.product

import local.androidrelay.companion.RelayIdentity

internal data class AccessibilityRebindPlan(val before: String, val removed: String, val targets: Set<String>) {
    fun restoreValue(current: String): String? = if (equivalent(current, removed)) before else null

    fun run(read: () -> String, write: (String) -> Boolean, settle: () -> Unit) {
        check(equivalent(read(), before)) { "settings_changed" }
        check(write(removed)) { "settings_write" }
        try { settle() }
        finally {
            val current = read()
            if (!equivalent(current, before)) {
                val restore = restoreValue(current) ?: error("settings_changed")
                check(write(restore)) { "settings_write" }
            }
        }
    }

    companion object {
        fun recoverReceipt(before: String, removed: String?, current: String,
            write: (String) -> Boolean, clear: () -> Unit, awaitBound: () -> Unit = {}): Boolean {
            val restore = removed != null && equivalent(current, removed)
            if (restore) check(write(before)) { "settings_write" }
            if (restore || equivalent(current, before)) awaitBound()
            clear()
            return restore
        }
        fun equivalent(a: String, b: String): Boolean =
            a.split(':').filter { it.isNotEmpty() }.map(::canonical).toSet() ==
                b.split(':').filter { it.isNotEmpty() }.map(::canonical).toSet()
        internal val owned = setOf(RelayIdentity.component("guard.GuardAccessibilityService"))
        internal fun entries(value: String): Set<String> = value.split(':').filter(String::isNotEmpty).map(::canonical).toSet()

        internal fun receiptTargets(before: String, removed: String?): Set<String> =
            (entries(before) - entries(removed.orEmpty())) intersect owned

        internal fun receiptConflicts(before: String, removed: String?, current: String): Boolean =
            !equivalent(current, before) && (removed == null || !equivalent(current, removed))

        internal fun completedRemoval(before: String, component: String, current: String): AccessibilityRebindPlan {
            check(component in owned && component in entries(before)) { "permission" }
            val removed = before.split(':').filter { canonical(it) != component }.joinToString(":")
            check(equivalent(current, removed)) { "settings_changed" }
            return AccessibilityRebindPlan(before, removed, setOf(component))
        }

        internal fun writeOwned(before: String, after: String, canWrite: Boolean,
            read: () -> String, write: (String) -> Boolean): Boolean {
            check(canWrite) { "phone_permission" }
            fun others(value: String) = value.split(':').filter { it.isNotEmpty() && canonical(it) !in owned }
            check(others(before) == others(after)) { "permission" }
            check(equivalent(read(), before)) { "settings_changed" }
            return write(after)
        }

        internal fun restoreMissing(enabled: String, hadOn: Map<String, Long>, confirmedExitAt: Long?): AccessibilityRebindPlan? {
            val stoppedAt = confirmedExitAt ?: return null
            val listed = entries(enabled)
            val missing = owned.filter { it !in listed && hadOn[it]?.let { seen -> seen <= stoppedAt } == true }.toSet()
            if (missing.isEmpty()) return null
            val restored = (enabled.split(':').filter(String::isNotEmpty) + missing).joinToString(":")
            return AccessibilityRebindPlan(restored, enabled, missing)
        }
        fun canonical(value: String): String {
            val parts = value.split('/', limit = 2)
            if (parts.size != 2) return value
            return parts[0] + "/" + if (parts[1].startsWith('.')) parts[0] + parts[1] else parts[1]
        }
        fun waitForSystemBind(enabled: () -> String, bound: () -> Set<String>, masterEnabled: Boolean = true,
            failed: Set<String> = emptySet(), clock: () -> Long = { System.nanoTime() / 1_000_000 },
            sleep: (Long) -> Unit = { Thread.sleep(it) }): AccessibilityRebindPlan? {
            var plan = create(enabled(), bound(), masterEnabled, failed)
            if (failed.isEmpty()) {
                val deadline = clock() + 5_000
                while (plan != null && clock() < deadline) {
                    sleep(100)
                    plan = create(enabled(), bound(), masterEnabled)
                }
            }
            return plan
        }
        fun create(enabled: String, bound: Set<String>, masterEnabled: Boolean = true,
            failed: Set<String> = emptySet()): AccessibilityRebindPlan? {
            if (!masterEnabled) return null
            val connected = bound.map(::canonical).toSet()
            val rejected = failed.map(::canonical).toSet()
            if (!connected.containsAll(rejected)) return null
            val live = connected - rejected
            val entries = enabled.split(':')
            val missing = entries.filter { canonical(it) in owned && canonical(it) !in live }.toSet()
            if (missing.isEmpty()) return null
            return AccessibilityRebindPlan(enabled, entries.filterNot { it in missing }.joinToString(":"), missing)
        }
    }
}

internal class AccessibilityGrantHistory(hadOn: Map<String, Long>) {
    var hadOn: Map<String, Long> = hadOn.filterKeys { it in AccessibilityRebindPlan.owned }
        private set
    private var listed: Set<String>? = null

    fun forget(components: Set<String>) { hadOn = hadOn - components }

    fun persisted(enabled: String): Map<String, Long> = hadOn.filterKeys { it in AccessibilityRebindPlan.entries(enabled) }

    fun observe(enabled: String, bound: Set<String>, now: Long, ownRemoval: Set<String> = emptySet()): Boolean {
        val current = AccessibilityRebindPlan.entries(enabled)
        val removed = listed.orEmpty() - current - ownRemoval
        val next = hadOn.toMutableMap().apply {
            removed.forEach(::remove)
            (current intersect bound.map(AccessibilityRebindPlan::canonical).toSet() intersect AccessibilityRebindPlan.owned)
                .forEach { if (it !in this) put(it, now) }
        }
        listed = current
        return (next != hadOn).also { hadOn = next }
    }
}
