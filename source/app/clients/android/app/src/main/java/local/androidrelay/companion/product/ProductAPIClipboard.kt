package local.androidrelay.companion.product

import local.androidrelay.companion.sharing.SharedClipboardStore
import local.androidrelay.companion.sharing.SharingValidation
import org.json.JSONObject
import java.util.UUID
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.protocolv2.*

internal fun ProductAPI.dispatchClipboard(action:String,p:JSONObject):JSONObject = when(action){
        "clipboardGet"->{val value=SharedClipboardStore.snapshot(context).optJSONObject("clipboard")
            JSONObject().put("text",value?.optString("text").orEmpty()).put("revision",value?.optLong("revision")?:0)
                .put("createdAtMilliseconds",value?.optLong("createdAtMilliseconds")?.takeIf { it > 0 } ?: JSONObject.NULL)}
        "clipboardImageGet"->local.androidrelay.companion.clipboard.ImageClipboardStore.snapshot(context)
        "clipboardImageRead"->local.androidrelay.companion.clipboard.ImageClipboardStore.read(context,p.getString("id"),p.getString("offset").toLong(),p.getString("length").toInt())
        "clipboardImageAck"->{local.androidrelay.companion.clipboard.ImageClipboardStore.acknowledge(context,p.getString("id"));ack(p.getString("id"),"complete")}
        "clipboardImageBegin"->local.androidrelay.companion.clipboard.IncomingClipboardImage.begin(context,p)
        "clipboardImagePut"->{check(!local.androidrelay.companion.clipboard.SensitiveClipboardImage.contains(p.getString("id"))) { "capability_required" };local.androidrelay.companion.clipboard.IncomingClipboardImage.append(context,p)}
        "clipboardImageFinish"->{check(!local.androidrelay.companion.clipboard.SensitiveClipboardImage.contains(p.getString("id"))) { "capability_required" };local.androidrelay.companion.clipboard.IncomingClipboardImage.finish(context,p.getString("id"))}
        "clipboardImageCancel"->{check(!local.androidrelay.companion.clipboard.SensitiveClipboardImage.contains(p.getString("id"))) { "capability_required" };local.androidrelay.companion.clipboard.IncomingClipboardImage.cancel(context,p.getString("id"));ack(p.getString("id"),"cancelled")}
        "clipboardAck"->{local.androidrelay.companion.bridge.ClipboardBridgeStore.acknowledge(context,p.getString("revision").toLong());ack("clipboard","complete")}
        "clipboardSet"->{val text=p.getString("text");require(text.toByteArray(Charsets.UTF_8).size in 1..ProtocolLimits.MAX_CLIPBOARD_BYTES)
            val observedAt = if (p.has("observedAtMilliseconds")) p.getString("observedAtMilliseconds").toLong().also {
                require(it > 0 && it <= System.currentTimeMillis() + 5_000)
            } else null
            SharedClipboardStore.receive(context,JSONObject().put("schemaVersion",SharingValidation.SCHEMA_VERSION)
                .put("eventID",UUID.randomUUID().toString()).put("text",text).put("createdAtMilliseconds",observedAt ?: System.currentTimeMillis())
                .put("phoneClockCalibrated", observedAt != null)
                .put("observedAgeMilliseconds",p.optString("observedAgeMilliseconds","0").toLong().coerceIn(0,120_000)))
            JSONObject().put("text","").put("revision",System.currentTimeMillis()).put("state","copied")}
        else->error("unsupported")
    }

internal fun ProductAPI.dispatchClipboardV2(request: V2ProductRequest): JSONObject {
    val p = JSONObject(request.parameters)
    val text = p.getString("text")
    require(text.toByteArray(Charsets.UTF_8).size in 1..ProtocolLimits.MAX_CLIPBOARD_BYTES)
    val revision = p.getString("revision")
    V2ClipboardResult(requestID = request.requestID, revision = revision, outcome = V2ClipboardOutcome.REJECTED).validate()
    val observedAt = p.optString("observedAtMilliseconds").toLongOrNull()?.also {
        require(it > 0 && it <= System.currentTimeMillis() + 5_000)
    }
    if (observedAt != null && local.androidrelay.companion.clipboard.ClipboardPendingLifetime.expired(observedAt, System.currentTimeMillis()))
        return JSONObject(V2ClipboardResult(requestID = request.requestID, revision = revision, outcome = V2ClipboardOutcome.EXPIRED).toMap())
    val result = SharedClipboardStore.receiveResult(context, JSONObject()
        .put("schemaVersion", SharingValidation.SCHEMA_VERSION).put("eventID", request.requestID)
        .put("text", text).put("createdAtMilliseconds", observedAt ?: System.currentTimeMillis())
        .put("oneTimeSensitive", p.optString("oneTimeSensitive") == "true")
        .put("phoneClockCalibrated", observedAt != null))
    val outcome = when (result) {
        ClipboardBridgeStore.MacWriteResult.APPLIED -> V2ClipboardOutcome.APPLIED
        ClipboardBridgeStore.MacWriteResult.OBSOLETE -> V2ClipboardOutcome.SUPERSEDED
        ClipboardBridgeStore.MacWriteResult.UNVERIFIED -> error("clipboard_write_unverified")
        ClipboardBridgeStore.MacWriteResult.FAILED -> V2ClipboardOutcome.REJECTED
    }
    return JSONObject(V2ClipboardResult(requestID = request.requestID, revision = revision, outcome = outcome,
        reason = if (outcome == V2ClipboardOutcome.REJECTED) V2ErrorCode.UNAVAILABLE else null).toMap())
}

internal fun ProductAPI.dispatchClipboardImageV2(action: String, p: JSONObject): JSONObject {
    val sensitive = local.androidrelay.companion.clipboard.SensitiveClipboardImage
    return when {
        action == "clipboardImageBegin" && p.optString("oneTimeSensitive") == "true" -> sensitive.begin(context, p)
        action == "clipboardImagePut" && sensitive.contains(p.getString("id")) -> sensitive.append(context, p)
        action == "clipboardImageFinish" && sensitive.contains(p.getString("id")) -> sensitive.finish(context, p.getString("id"))
        action == "clipboardImageCancel" && sensitive.contains(p.getString("id")) -> { sensitive.cancel(context, p.getString("id")); ack(p.getString("id"), "cancelled") }
        else -> dispatchClipboard(action, p)
    }
}

internal fun ProductAPI.dispatchClipboardReadV2(action: String, p: JSONObject, owner: String?): JSONObject {
    val once = local.androidrelay.companion.clipboard.ClipboardOneTimeOffer
    return when (action) {
        "clipboardGet" -> once.text(owner) ?: dispatchClipboard(action, p)
        "clipboardImageGet" -> once.image(owner)?.let { JSONObject().put("image", it) } ?: dispatchClipboard(action, p)
        "clipboardImageRead" -> once.read(owner, p.getString("id"), p.getString("offset").toLong(), p.getString("length").toInt()) ?: dispatchClipboard(action, p)
        "clipboardAck", "clipboardImageAck" -> {
            val id = p.getString(if (action == "clipboardAck") "revision" else "id")
            if (once.acknowledge(owner, id, p.optString("outcome").takeIf { p.has("outcome") }, action == "clipboardAck")) {
                ProductSignals.changed(); ack(id, "complete")
            }
            else dispatchClipboard(action, p)
        }
        else -> error("unsupported")
    }
}
