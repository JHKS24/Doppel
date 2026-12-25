package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.product.ProductAPI

internal class RelayRequestDispatcher(private val channel: RelaySecureChannel, private val queues: RelayWorkQueues,
    private val execute: (V2ProductRequest) -> V2ProductReply, private val journal: RelayActionJournal,
    private val now: () -> Long, private val statusTiming: RelayStatusDispatchTiming = RelayStatusDispatchTiming()) {
    fun dispatch(request: V2ProductRequest, current: () -> Boolean, reply: (RelayDispatchReply) -> Unit) =
        dispatch(request, current, execute, reply)
    fun dispatch(request: V2ProductRequest, current: () -> Boolean,
        executeScoped: (V2ProductRequest) -> V2ProductReply, reply: (RelayDispatchReply) -> Unit,
        completionCurrent: () -> Boolean = current) {
        val timing = if (request.action == "status") statusTiming.queued() else null
        val work: (() -> Unit) -> Unit = task@{ done ->
            if (!current()) { timing?.retiredBeforeWork(); done(); return@task }
            timing?.start()
            val completed: (Result<V2ProductReply>) -> Unit = { outcome ->
                try {
                    val result = outcome.fold({
                        RelayDispatchReply(V2RefusalNames.readable(it, channel.negotiatedCapabilities), rowBase = if (request.action == "notifications") request.parameters["rowBase"] as? String else null)
                    }, { failure ->
                        val error = failure as? Exception ?: IllegalStateException(failure)
                        RelayDispatchReply(V2ProductReply(requestID = request.requestID, ok = false, code = ProductAPI.v2Failure(error, channel.negotiatedCapabilities)),
                            (error as? RelayRefusal)?.reason)
                    })
                    if (completionCurrent()) {
                        val prepared = RelayStatusDispatchTiming.measure(timing, RelayStatusDispatchTiming.Phase.PREFLIGHT) { preflight(result) }
                        RelayStatusDispatchTiming.measure(timing, RelayStatusDispatchTiming.Phase.REPLY) { reply(prepared) }
                        timing?.replyReturned()
                    } else timing?.retiredBeforeReply()
                } finally { timing?.finish(); done() }
            }
            try {
                val execute: ((Result<V2ProductReply>) -> Unit) -> Unit = { result ->
                    if (request.action in setOf("findPhone", "findPhoneStop")) {
                        local.androidrelay.companion.product.ProductFindPhone.post {
                            val value = runCatching { executeScoped(request) }
                            RelayExecution.inbound.execute { result(value) }
                        }
                    } else {
                      val outcome = runCatching {
                        RelayStatusDispatchTiming.measure(timing, RelayStatusDispatchTiming.Phase.EXECUTE) {
                            if (request.action == "relayActionReceipt") {
                                val id = request.parameters["requestID"] as? String ?: error("invalid")
                                val receipt = journal.receipt(id) ?: error("not_found")
                                V2ProductReply(requestID = request.requestID, ok = true, result = mapOf("requestID" to receipt.requestID,
                                    "action" to receipt.action, "state" to receipt.state.name.lowercase(), "reply" to receipt.reply?.let { V2RefusalNames.readable(it, channel.negotiatedCapabilities) }?.toMap()))
                            } else executeScoped(request)
                        }
                      }
                      val pending = outcome.exceptionOrNull() as? local.androidrelay.companion.notifications.NotificationClearPending
                      if (pending == null) result(outcome)
                      else pending.completion.whenComplete { value, failure ->
                          RelayExecution.inbound.execute {
                              result(runCatching {
                                  if (failure != null) throw (failure.cause ?: failure)
                                  V2ProductReply(requestID = request.requestID, ok = true,
                                      result = V2JSON.parse(value.toString().toByteArray(Charsets.UTF_8)))
                              })
                          }
                      }
                    }
                }
                if (request.action in MUTATIONS) journal.executeAsync(request, execute, completed) else execute(completed)
            } catch (error: Exception) { completed(Result.failure(error)) }
        }
        if (!queues.requestAsync(request, work)) reply(RelayDispatchReply(
            V2ProductReply(requestID = request.requestID, ok = false, code = V2ErrorCode.BUSY), RelayRefusalReason.lane(request.action)))
    }
    companion object {
        fun preflight(reply: RelayDispatchReply): RelayDispatchReply = try {
            require(reply.prepared().bytes.size <= V2JSON.MAXIMUM_BYTES - 32) { "size" }; reply
        }
            catch (_: Exception) { RelayDispatchReply(V2ProductReply(requestID = reply.requestID, ok = false, code = V2ErrorCode.SIZE)) }
        val MUTATIONS = setOf("createFolder", "phoneFeatureEnable", "adbUserEnable", "connectionDebugging", "wirelessAdbRestoreConsent", "callAnswer", "callReject", "callEnd", "callDial", "sendSMS", "sendMMS",
            "notification", "notificationAction", "notificationClearAll", "mediaCommand", "clipboardSet", "clipboardAck",
            "clipboardImageFinish", "clipboardImageAck", "findPhone", "findPhoneStop", "setDnd", "finish", "ackFile", "phoneControl", "latencyProbeStart", "notificationPolicySet", "notificationRetainedDelete")
    }
}
