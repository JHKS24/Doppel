package local.androidrelay.companion.product

import local.androidrelay.companion.notifications.NotificationMetadata
import local.androidrelay.companion.notifications.NotificationSnapshotReader
import local.androidrelay.companion.notifications.NotificationPrivacyPolicy
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import org.json.JSONObject

internal fun ProductAPI.dispatchNotifications(action:String,p:JSONObject):JSONObject = when(action){
        "notifications"->NotificationSnapshotReader.read()
        "notificationDetail"->RelayNotificationListenerService.detail(p.getString("id"))
        "notificationAction"->RelayNotificationListenerService.performAction(p)
        "notification"-> { check(RelayNotificationListenerService.dismiss(p.getString("id"))){"permission"};ack(p.getString("id"),"requested") }
        "notificationClearAll"-> {
            val requestID = p.getString("requestID")
            RelayNotificationListenerService.dismissAll(requestID)
            ack(requestID, "requested")
        }
        else->error("unsupported")
    }

internal fun ProductAPI.dispatchNotificationsV2(action: String, p: JSONObject, paging: Boolean, requestID: String? = null,
    authorized: () -> Boolean = { true }): JSONObject = when (action) {
    "notifications" -> NotificationSnapshotReader.read(fieldsV2 = true, paging = paging)
    "notificationDetail" -> RelayNotificationListenerService.detail(p.getString("id"), fieldsV2 = true,
        allowSensitiveContent = NotificationPrivacyPolicy.explicitDetail(p.keys().asSequence().associateWith { p.get(it) }),
        revision = p.optString("logicalRevision"), me = NotificationMetadata.text(p.optString("me"), 40))
    "notificationAction" -> RelayNotificationListenerService.performAction(p, fieldsV2 = true)
    "notification" -> {
        val request = exactNotificationDismissal(p, local.androidrelay.companion.relay.RelayObservations.publisher.sourceEpoch, requestID)
        val receipt: (JSONObject) -> JSONObject = { result ->
            exactNotificationDismissalReceipt(p.getString("id"), result)
        }
        try { receipt(RelayNotificationListenerService.clearExact(request, single = true, authorized = authorized)) }
        catch (pending: local.androidrelay.companion.notifications.NotificationClearPending) {
            throw local.androidrelay.companion.notifications.NotificationClearPending(pending.completion.thenApply(receipt))
        }
    }
    "notificationClearAll" -> {
        val body = local.androidrelay.companion.protocolv2.V2JSON.parse(p.getJSONObject("body").toString().toByteArray())
        check(p.getString("sourceEpoch") == local.androidrelay.companion.relay.RelayObservations.publisher.sourceEpoch) { "source_changed" }
        val request = local.androidrelay.companion.protocolv2.V2ClearAllRequest.fromMap(body)
        check(request.requestID == p.getString("requestID")) { "invalid" }
        RelayNotificationListenerService.clearExact(request, authorized = authorized)
    }
    else -> dispatchNotifications(action, p)
}

internal fun exactNotificationDismissalReceipt(id: String, result: JSONObject): JSONObject {
    val outcome = result.getJSONArray("results").getJSONObject(0).getString("outcome")
    when (outcome) {
        "dismissed", "already_absent" -> Unit
        "stale" -> error("stale_revision")
        "not_clearable" -> error("unsupported_operation")
        "permission" -> error("permission")
        else -> error("invalid")
    }
    return JSONObject().put("id", id).put("offset", 0).put("state", if (outcome == "already_absent") outcome else "requested")
}

internal fun exactNotificationDismissal(p: JSONObject, sourceEpoch: String, requestID: String? = null): local.androidrelay.companion.protocolv2.V2ClearAllRequest {
    check(p.getString("sourceEpoch") == sourceEpoch) { "source_changed" }
    return local.androidrelay.companion.protocolv2.V2ClearAllRequest(requestID = requestID ?: p.getString("requestID"),
        items = listOf(local.androidrelay.companion.protocolv2.V2ClearItem(p.getString("id"), p.getString("logicalRevision"))))
}
