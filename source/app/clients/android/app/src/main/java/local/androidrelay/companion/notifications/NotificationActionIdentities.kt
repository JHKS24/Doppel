package local.androidrelay.companion.notifications

import java.util.UUID

internal class NotificationActionIdentities<T>(private val capacity: Int = 10_000 * 5) {
    sealed interface Role {
        data class Position(val value: String) : Role
        data class Reply<T>(val conversation: String, val token: T, val inputs: List<String>) : Role
    }
    private data class Slot(val key: String, val role: Role)
    private data class Entry<T>(val revision: Long, val token: T, val metadata: String, val scope: String?, val id: String)
    private val entries = LinkedHashMap<Slot, Entry<T>>(16, 0.75f, true)
    private val slotsByKey = mutableMapOf<String, MutableSet<Slot>>()

    fun buttonID(key: String, revision: Long, incoming: Long?, index: Int, token: T, kind: String,
        title: String?, inputs: List<String>, conversation: String?): String {
        val reply = kind == "reply"
        val scope = conversation.takeIf { reply }
        val label = if (scope != null) "" else title.orEmpty()
        val metadata = (listOf(kind, conversation.orEmpty(), label) + inputs).joinToString("") { it.length.toString() + ":" + it }
        return id(key, if (reply) revision else incoming ?: revision, buttonRole(index, token, kind, inputs, conversation), token, metadata, scope)
    }

    fun buttonRole(index: Int, token: T, kind: String, inputs: List<String>, conversation: String?): Role =
        if (kind == "reply" && conversation != null) Role.Reply(conversation, token, inputs) else Role.Position("action:$index")

    fun id(key: String, revision: Long, role: String, token: T, metadata: String = "", stableScope: String? = null): String =
        id(key, revision, Role.Position(role), token, metadata, stableScope)

    @Synchronized private fun id(key: String, revision: Long, role: Role, token: T, metadata: String, stableScope: String?): String {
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
    @Synchronized fun retainRoles(key: String, roles: Set<Role>) { slotsByKey[key]?.filter { it.role !in roles }?.forEach(::remove) }
    @Synchronized fun clear() { entries.clear(); slotsByKey.clear() }
}
