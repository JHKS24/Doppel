package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*

internal class GatewayGuardCompletion(private val closeOwner: () -> Unit) {
    private val lock = Any()
    private var releasing = false
    private var ended = false
    private var terminalConsumed = false
    private var completed: Pair<V2GatewayOperation, V2GatewayResult>? = null
    fun helperEnded() {
        val close = synchronized(lock) { ended = true; terminalConsumed && !releasing }
        if (close) closeOwner()
    }
    fun exchange(command: V2GatewayOperation, receipt: () -> V2GatewayResult, power: () -> Unit): V2GatewayResult {
        if (command.operation != V2HelperOperation.GUARDRELEASE) {
            try {
                return receipt()
            } catch (error: Exception) {
                closeOwner()
                throw error
            }
        }
        synchronized(lock) {
            completed?.let { (old, result) ->
                check(old.resourceID == command.resourceID && old.parameters == command.parameters) { "permission" }
                return result.copy(requestID = command.requestID)
            }
            check(!releasing) { "busy" }; releasing = true
        }
        try {
            val released = receipt()
            check(released.ok && released.guardPhase == V2GuardPhase.RELEASED) { "unavailable" }
            val result = if (command.parameters["action"] == "show") released else released.copy(
                guardPowerOutcome = try { power(); V2GuardPowerOutcome.APPLIED } catch (_: Exception) { V2GuardPowerOutcome.UNAVAILABLE })
            synchronized(lock) { completed = command to result }
            return result
        } finally {
            val close = synchronized(lock) { releasing = false; terminalConsumed = true; ended }
            if (close) closeOwner()
        }
    }
}
