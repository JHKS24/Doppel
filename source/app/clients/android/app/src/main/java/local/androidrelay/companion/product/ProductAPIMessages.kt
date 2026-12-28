package local.androidrelay.companion.product

import local.androidrelay.companion.messages.MessageStoreReader
import org.json.JSONObject

internal fun ProductAPI.dispatchMessages(action:String,p:JSONObject):JSONObject = when(action){
        "threads"->MessageStoreReader.threads(context)
        "messages"->MessageStoreReader.messages(context,p.getString("id"))
        "messageRead"->local.androidrelay.companion.messages.MessageReadMark.mark(context,p.getString("items"))
        "sendSMS"->ProductSMS.send(context,p)
        "smsReceipt"->ProductSMS.receipt(context,p.getString("id"))
        "subscriptions"->ProductSubscriptions.list(context)
        "mmsAttachmentPrepare"->local.androidrelay.companion.messages.MmsTransferStore.prepare(context,p.getString("id"))
        "mmsAttachmentRead"->local.androidrelay.companion.messages.MmsTransferStore.read(context,p)
        "mmsAttachmentDiscard"->local.androidrelay.companion.messages.MmsTransferStore.discard(context,p.getString("id"))
        "mmsOffer"->local.androidrelay.companion.messages.MmsTransferStore.offer(context,p)
        "mmsPut"->local.androidrelay.companion.messages.MmsTransferStore.append(context,p)
        "mmsFinish"->local.androidrelay.companion.messages.MmsTransferStore.finish(context,p.getString("id"))
        "sendMMS"->local.androidrelay.companion.messages.ProductMMS.send(context,p)
        "mmsReceipt"->local.androidrelay.companion.messages.ProductMMS.receipt(context,p.getString("id"))
        else->error("unsupported")
    }

internal fun ProductAPI.dispatchMessagesV2(action: String, p: JSONObject, paging: Boolean, limits: Boolean = false,
    requestID: String? = null, registerRead: local.androidrelay.companion.relay.RelayProviderReadRegistration? = null,
    readThreads: ((local.androidrelay.companion.relay.RelayPageRead) -> List<JSONObject>)? = null): JSONObject = when (action) {
    "threads" -> local.androidrelay.companion.relay.RelayPageRead(requestID, registerRead).use { read ->
        read.check()
        check(ProductDevice.granted(context, android.Manifest.permission.READ_SMS)) { "permission" }
        JSONObject().put("permissionGranted", true).put("threads", org.json.JSONArray(
            if (paging) emptyList<JSONObject>() else readThreads?.invoke(read)
                ?: local.androidrelay.companion.messages.MessageProviderReader.threads(context, read, 250, 600 * 1024)))
            .put("complete", false).put("pagingAvailable", paging).put("mmsLimitsAvailable", limits)
    }
    "messages" -> local.androidrelay.companion.relay.RelayPageRead(requestID, registerRead).use { read ->
        read.check()
        check(ProductDevice.granted(context, android.Manifest.permission.READ_SMS)) { "permission" }
        JSONObject().put("permissionGranted", true).put("messages", org.json.JSONArray(
            local.androidrelay.companion.messages.MessageProviderReader.messages(context, p.getString("id"), null, read)))
    }
    "sendSMS", "smsReceipt", "sendMMS", "mmsReceipt" -> try { messageReceiptV2(dispatchMessages(action, p)) }
        catch (failure: local.androidrelay.companion.messages.MessageSizeFailure) {
            messageSizeRefusal(p.getString("id"), failure)
        }
    "subscriptions" -> ProductSubscriptions.list(context, includeRevision = true)
    "mmsLimits" -> ProductSubscriptions.mmsLimits(context)
    "messageContacts" -> ProductDevice.contacts(context, p, stable = true)
    else -> dispatchMessages(action, p)
}

internal fun messageSizeRefusal(id: String, failure: local.androidrelay.companion.messages.MessageSizeFailure): JSONObject =
    JSONObject().put("type", "messageReceipt").put("requestID", id).put("state", "failed")
        .put("partsTotal", 1).put("partsSent", 0).put("partsDelivered", 0).put("sizeFailure", failure.json())

internal fun messageReceiptV2(value: JSONObject): JSONObject {
    val total = value.optInt("parts", 1).coerceIn(1, 255)
    val mms = value.optBoolean("mms") || value.has("attachmentID")
    val sent = if (mms && value.optString("state") == "sent") 1 else (0 until total).count { value.optBoolean("sent_$it") }
    val delivered = (0 until total).count { value.optBoolean("delivered_$it") }
    val state = if (value.optInt("journalVersion") != 2 && total > 1 && value.optString("state") == "failed") "unknown" else when (value.optString("state")) {
        "queued" -> "submitted"
        "partial" -> "partially_sent"
        else -> value.optString("state", "unknown")
    }
    return JSONObject().put("type", "messageReceipt").put("requestID", value.getString("id"))
        .put("state", state).put("partsTotal", total).put("partsSent", sent).put("partsDelivered", delivered).apply {
            if (value.has("actualSubscriptionID")) put("actualSubscriptionID", value.getInt("actualSubscriptionID"))
            if (value.has("providerID")) put("providerID", (if (mms) "mms-" else "") + value.getString("providerID"))
        }
}
