package local.androidrelay.companion.adb

internal class DebuggingPauseRecord(
    private val read: (String) -> Boolean,
    private val write: (String, Boolean) -> Boolean,
    load: () -> Set<String>,
    private val save: (Set<String>) -> Boolean,
) {
    private var before = load()
    private var visiting = false

    @Synchronized fun active() = visiting || before.isNotEmpty()
    @Synchronized fun holds(key: String) = key in before
    @Synchronized fun holdsAny() = before.isNotEmpty()

    @Synchronized fun front(): Set<String> {
        val on = SETTINGS.filter(read)
        if ((before + on) != before) {
            check(save(before + on)) { "unavailable" }
            before = before + on
        }
        visiting = true
        on.forEach { runCatching { write(it, false) } }
        val refused = on.filter(read)
        keep(before - refused.toSet())
        return on.toSet() - refused.toSet()
    }

    @Synchronized fun home(allowed: Boolean): Set<String> {
        visiting = false
        val restored = if (allowed) before.filter { key ->
            runCatching { read(key) || write(key, true) }.getOrDefault(false)
        }.toSet() else before
        keep(before - restored)
        return restored
    }

    @Synchronized fun person(keys: Set<String>) = keep(before - keys)

    @Synchronized fun observed() = keep(before.filterNot(read).toSet())

    @Synchronized fun automatic(key: String, turnOn: () -> Boolean): Boolean {
        if (!active()) return turnOn()
        keep(before + key)
        return false
    }

    private fun keep(next: Set<String>) {
        if (next == before) return
        before = next
        save(next)
    }

    companion object {
        const val USB = "adb_enabled"
        const val WIRELESS = "adb_wifi_enabled"
        val SETTINGS = listOf(USB, WIRELESS)
    }
}
