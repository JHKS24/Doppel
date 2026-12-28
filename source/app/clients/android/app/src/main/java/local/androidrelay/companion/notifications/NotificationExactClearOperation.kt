package local.androidrelay.companion.notifications

import local.androidrelay.companion.protocolv2.*
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CompletableFuture

internal class NotificationClearPending(val completion: CompletableFuture<JSONObject>) : RuntimeException()

internal class NotificationExactClearOperation(val request: V2ClearAllRequest, saved: JSONObject? = null) {
    private val submitted = mutableSetOf<String>()
    private val outcomes = linkedMapOf<String, V2ClearOutcome>()
    init {
        val ids = request.items.mapTo(hashSetOf()) { it.id }
        require(ids.size == request.items.size) { "invalid" }
        val states = saved?.optJSONArray("states")
        if (states != null) {
            require(states.length() == request.items.size) { "invalid" }
            request.items.forEachIndexed { index, item ->
                when (val state = states.get(index)) {
                    false -> Unit
                    true -> submitted += item.id
                    else -> outcomes[item.id] = V2ClearOutcome.entries.first { it.wire == state }
                }
            }
        } else if (saved != null) {
            val values = saved.optJSONArray("submitted")
            if (values == null) submitted.addAll(request.items.map { it.id })
            else repeat(values.length()) { submitted += values.getString(it) }
            val results = saved.optJSONArray("results") ?: JSONArray()
            repeat(results.length()) { i ->
                val value = results.getJSONObject(i)
                outcomes[value.getString("id")] = V2ClearOutcome.entries.first { it.wire == value.getString("outcome") }
            }
            check(ids.containsAll(submitted) && ids.containsAll(outcomes.keys)) { "invalid" }
        }
    }
    val complete: Boolean get() = outcomes.size == request.items.size
    fun checkpoint(): JSONObject {
        if (complete) return snapshot()
        val states = JSONArray()
        for (item in request.items) states.put(outcomes[item.id]?.wire ?: (item.id in submitted))
        return JSONObject().put("pending", true).put("states", states)
    }
    fun snapshot(): JSONObject {
        val result = JSONObject().put("type", "clearAllResult").put("requestID", request.requestID)
            .put("results", JSONArray(request.items.mapNotNull { item ->
                outcomes[item.id]?.let { V2ClearItemResult(item.id, it).toMap() }
            }))
        if (!complete) result.put("pending", true).put("submitted", JSONArray(submitted.toList()))
        return result
    }
    fun advance(read: (fresh: Boolean) -> List<NotificationExactClear.Current>, mayContinue: () -> Boolean,
        persist: () -> Unit, cancel: (NotificationExactClear.Current, () -> Unit) -> V2ClearOutcome?) {
        if (complete || !mayContinue()) return
        val initial = read(false)
        if (!mayContinue()) return
        val byID = initial.asReversed().associateBy { it.id }
        for (item in request.items) {
            if (item.id !in submitted || item.id in outcomes) continue
            val active = byID[item.id]
            if (active == null) outcomes[item.id] = V2ClearOutcome.DISMISSED
            else if (active.revision != item.logicalRevision) outcomes[item.id] = V2ClearOutcome.STALE
            else if (!active.clearable) outcomes[item.id] = V2ClearOutcome.NOT_CLEARABLE
        }
        val selected = request.items.associate { it.id to it.logicalRevision }
        val (summaries, childrenFirst) = request.items.partition { byID[it.id]?.summary == true }
        val alreadySubmitted = submitted.size
        for (item in childrenFirst + summaries) {
            if (item.id in outcomes || item.id in submitted || !mayContinue()) continue
            val known = byID[item.id]
            val active = if (known?.summary == true && submitted.size > alreadySubmitted) read(true) else initial
            if (!mayContinue()) return
            val value = if (known?.summary == true) active.firstOrNull { it.id == item.id } else known
            val outcome = when {
                value == null -> V2ClearOutcome.ALREADY_ABSENT
                value.revision != item.logicalRevision -> V2ClearOutcome.STALE
                !value.clearable -> V2ClearOutcome.NOT_CLEARABLE
                else -> {
                    if (value.summary) {
                        val children = active.filter { it.group == value.group && it.id != value.id }
                        if (children.any { !it.clearable || selected[it.id] != it.revision || it.id in outcomes }) {
                            outcomes[item.id] = V2ClearOutcome.NOT_CLEARABLE
                            continue
                        }
                        if (children.isNotEmpty()) continue
                    }
                    try {
                        cancel(value) {
                            submitted += item.id
                            persist()
                        }
                    } catch (error: Exception) {
                        if (item.id in submitted) throw error
                        if (error is SecurityException) V2ClearOutcome.PERMISSION else V2ClearOutcome.FAILED
                    }
                }
            }
            if (outcome != null) outcomes[item.id] = outcome
        }
    }
}
