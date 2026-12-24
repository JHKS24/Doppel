package local.androidrelay.companion.notifications

import local.androidrelay.companion.protocolv2.*

internal object NotificationExactClear {
    data class Current(val id: String, val revision: String, val clearable: Boolean,
        val group: String? = null, val summary: Boolean = false)
    fun cancelCurrent(expected: Current, readTarget: () -> Current?, mayContinue: () -> Boolean,
        groupPermits: () -> Boolean, cancelAndConfirm: (String) -> Boolean): V2ClearOutcome =
        requestCurrent(expected, readTarget, mayContinue, groupPermits, {}, cancelAndConfirm) ?: V2ClearOutcome.FAILED

    fun requestCurrent(expected: Current, readTarget: () -> Current?, mayContinue: () -> Boolean,
        groupPermits: () -> Boolean, beforeCancel: () -> Unit, cancelAndConfirm: (String) -> Boolean): V2ClearOutcome? {
        if (!mayContinue()) return V2ClearOutcome.FAILED
        val fresh = readTarget()
        if (!mayContinue()) return V2ClearOutcome.FAILED
        if (fresh == null) return V2ClearOutcome.ALREADY_ABSENT
        if (fresh.id != expected.id) return V2ClearOutcome.FAILED
        if (fresh.revision != expected.revision) return V2ClearOutcome.STALE
        if (!fresh.clearable || fresh.group != expected.group || fresh.summary != expected.summary)
            return V2ClearOutcome.NOT_CLEARABLE
        if (!groupPermits()) return V2ClearOutcome.NOT_CLEARABLE
        if (!mayContinue()) return V2ClearOutcome.FAILED
        beforeCancel()
        if (!mayContinue()) return V2ClearOutcome.FAILED
        val absent = cancelAndConfirm(expected.id)
        return if (absent && mayContinue()) V2ClearOutcome.DISMISSED else null
    }
    fun execute(request: V2ClearAllRequest, read: () -> List<Current>, cancelAndConfirm: (String) -> Boolean,
        mayContinue: () -> Boolean = { true }, cancelVerified: ((Current) -> V2ClearOutcome)? = null): V2ClearAllResult {
        require(request.items.map { it.id }.distinct().size == request.items.size) { "invalid" }
        var interrupted = false
        fun current() = !interrupted && !Thread.currentThread().isInterrupted && mayContinue()
        fun failed(outcome: V2ClearOutcome) = V2ClearAllResult(requestID = request.requestID,
            results = request.items.map { V2ClearItemResult(it.id, outcome) })
        if (!current()) return failed(V2ClearOutcome.FAILED)
        val initial = try { read().also { if (!current()) return failed(V2ClearOutcome.FAILED) } }
        catch (_: InterruptedException) { Thread.currentThread().interrupt(); return failed(V2ClearOutcome.FAILED) }
        catch (_: SecurityException) { return failed(V2ClearOutcome.PERMISSION) }
        catch (_: Exception) { return failed(V2ClearOutcome.FAILED) }
        val selected = request.items.associate { it.id to it.logicalRevision }
        val completed = mutableMapOf<String, V2ClearOutcome>()
        val byID = initial.asReversed().associateBy { it.id }
        val (summaries, childrenFirst) = request.items.partition { byID[it.id]?.summary == true }
        for (item in childrenFirst + summaries) {
            completed[item.id] = try {
                if (!current()) { completed[item.id] = V2ClearOutcome.FAILED; continue }
                val known = byID[item.id]
                val active = if (cancelVerified != null && known?.summary == false) initial else read()
                if (!current()) { completed[item.id] = V2ClearOutcome.FAILED; continue }
                val value = if (cancelVerified != null && known?.summary == false) known else active.firstOrNull { it.id == item.id }
                when {
                    value == null -> V2ClearOutcome.ALREADY_ABSENT
                    value.revision != item.logicalRevision -> V2ClearOutcome.STALE
                    !value.clearable -> V2ClearOutcome.NOT_CLEARABLE
                    value.summary && active.any { it.group == value.group && it.id != value.id &&
                        (!it.clearable || selected[it.id] != it.revision || completed[it.id] !in
                            setOf(V2ClearOutcome.DISMISSED, V2ClearOutcome.ALREADY_ABSENT)) } -> V2ClearOutcome.NOT_CLEARABLE
                    !current() -> V2ClearOutcome.FAILED
                    else -> {
                        val outcome = cancelVerified?.invoke(value) ?: if (cancelAndConfirm(item.id))
                            V2ClearOutcome.DISMISSED else V2ClearOutcome.FAILED
                        if (current()) outcome else V2ClearOutcome.FAILED
                    }
                }
            } catch (_: InterruptedException) {
                interrupted = true; Thread.currentThread().interrupt(); V2ClearOutcome.FAILED
            } catch (_: SecurityException) { V2ClearOutcome.PERMISSION }
              catch (_: Exception) { V2ClearOutcome.FAILED }
        }
        return V2ClearAllResult(requestID = request.requestID,
            results = request.items.map { V2ClearItemResult(it.id, checkNotNull(completed[it.id])) })
    }
}
