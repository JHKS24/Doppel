package local.androidrelay.companion.notifications

import java.util.UUID

internal class NotificationActionIdentities<T>(private val capacity: Int = 10_000 * 5) {
    private data class Slot(val key: String, val role: String)
    private data class Entry<T>(val revision: Long, val token: T, val metadata: String, val scope: String?, val id: String)
    private val entries = LinkedHashMap<Slot, Entry<T>>(16, 0.75f, true)
    private val slotsByKey = mutableMapOf<String, MutableSet<Slot>>()

    @Synchronized fun id(key: String, revision: Long, role: String, token: T, metadata: String = "", stableScope: String? = null): String {
        val slot = Slot(key, role)
        val prior = entries[slot]
        if (prior != null && (prior.revision == revision || stableScope != null) && prior.scope == stableScope && prior.token == token && prior.metadata == metadata) return prior.id
        val next = Entry(revision, token, metadata, stableScope, UUID.randomUUID().toString())
        entries[slot] = next
        slotsByKey.getOrPut(key) { mutableSetOf() }.add(slot)
        while (entries.size > capacity) remove(entries.keys.first())
        return next.id
    }

    private fun remove(slot: Slot) {
        entries.remove(slot)
        slotsByKey[slot.key]?.let { slots -> if (slots.remove(slot) && slots.isEmpty()) slotsByKey.remove(slot.key) }
    }
    @Synchronized fun forget(key: String) { slotsByKey.remove(key)?.forEach { entries.remove(it) } }
    @Synchronized fun retain(keys: Set<String>) { slotsByKey.keys.filter { it !in keys }.forEach(::forget) }
    @Synchronized fun retainRoles(key: String, roles: Set<String>) { slotsByKey[key]?.filter { it.role !in roles }?.forEach(::remove) }
    @Synchronized fun clear() { entries.clear(); slotsByKey.clear() }
}
