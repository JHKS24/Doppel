package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import java.util.concurrent.RejectedExecutionException

enum class RelayRefusalReason(val number: Long) {
    PRODUCT_LANE(1), INTERACTIVE_LANE(2), FILE_LANE(3), PAGE_COUNT(4), PAGE_MEMORY(5),
    PREVIEW_POOL(6), CONTROL_LANE(7), QUEUE_DEADLINE(8), PAGE_DEADLINE(9);
    companion object {
        internal fun lane(action: String) = when (action) {
            "relayPing", "relaySync", "contentSyncSettings", NativeLANPromotion.ACTION -> CONTROL_LANE
            in RelayWorkQueues.INTERACTIVE -> INTERACTIVE_LANE
            in RelayWorkQueues.FILE_ACTIONS -> FILE_LANE
            else -> PRODUCT_LANE
        }
    }
}

class RelayRefusal(val reason: RelayRefusalReason, val code: V2ErrorCode = V2ErrorCode.BUSY) :
    RejectedExecutionException(code.wire)

internal class RelayDispatchReply(private val reply: V2ProductReply, val refusalReason: RelayRefusalReason? = null,
    val requiresPrimary: Boolean = false, private val rowBase: String? = null) : V2Wire {
    private var preparedRecord: RelayQueuedObservation.Prepared? = null
    internal fun prepared(): RelayQueuedObservation.Prepared = preparedRecord ?:
        RelayQueuedObservation.Prepared(V2JSON.encode(this), V2RecordKind.PRODUCT_REPLY, rowBase).also { preparedRecord = it }
    fun requiringPrimary(required: Boolean) = RelayDispatchReply(reply, refusalReason, required, rowBase).also {
        it.preparedRecord = preparedRecord
    }
    val ok get() = reply.ok
    val code get() = reply.code
    val requestID get() = reply.requestID
    override fun validate() { reply.validate(); require(refusalReason == null || !ok) }
    override fun toMap(): Map<String, Any?> = reply.toMap() +
        (refusalReason?.let { mapOf("refusalReason" to it.number) } ?: emptyMap())
}
