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
        require(request.items.map { it.id }.distinct().size == request.items.size) { "invalid" }
        if (saved != null) {
            val values = saved.optJSONArray("submitted")
            if (values == null) submitted.addAll(request.items.map { it.id })
            else repeat(values.length()) { submitted += values.getString(it) }
            val results = saved.optJSONArray("results") ?: JSONArray()
            repeat(results.length()) { i ->
                val value = results.getJSONObject(i)
                outcomes[value.getString("id")] = V2ClearOutcome.entries.first { it.wire == value.getString("outcome") }
            }
            check((submitted + outcomes.keys).all { id -> request.items.any { it.id == id } }) { "invalid" }
        }
    }
    val complete: Boolean get() = outcomes.size == request.items.size
    fun snapshot(): JSONObject {
        val result = JSONObject().put("type", "clearAllResult").put("requestID", request.requestID)
            .put("results", JSONArray(request.items.mapNotNull { item ->
                outcomes[item.id]?.let { V2ClearItemResult(item.id, it).toMap() }
            }))
        if (!complete) result.put("pending", true).put("submitted", JSONArray(submitted.toList()))
        return result
    }
    fun advance(read: () -> List<NotificationExactClear.Current>, mayContinue: () -> Boolean,
        persist: () -> Unit, cancel: (NotificationExactClear.Current, () -> Unit) -> V2ClearOutcome?) {
        if (complete || !mayContinue()) return
        val initial = read()
        if (!mayContinue()) return
        for (item in request.items.filter { it.id in submitted && it.id !in outcomes }) {
            val active = initial.firstOrNull { it.id == item.id }
            if (active == null) outcomes[item.id] = V2ClearOutcome.DISMISSED
            else if (active.revision != item.logicalRevision) outcomes[item.id] = V2ClearOutcome.STALE
        }
        val selected = request.items.associate { it.id to it.logicalRevision }
        val ordered = request.items.sortedBy { item -> initial.firstOrNull { it.id == item.id }?.summary == true }
        for (item in ordered) {
            if (item.id in outcomes || item.id in submitted || !mayContinue()) continue
            val known = initial.firstOrNull { it.id == item.id }
            val active = if (known?.summary == true) read() else initial
            if (!mayContinue()) return
            val value = active.firstOrNull { it.id == item.id }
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
