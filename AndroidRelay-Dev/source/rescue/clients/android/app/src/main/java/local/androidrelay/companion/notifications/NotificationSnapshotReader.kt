package local.androidrelay.companion.notifications

import android.content.Context
import local.androidrelay.companion.NotificationPreview
import local.androidrelay.companion.product.*
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.relay.*
import org.json.JSONArray
import org.json.JSONObject

object NotificationSnapshotReader {
    private val sourceSession = java.util.UUID.randomUUID().toString()
    private var sequence = 0L
    private var registered = false

    @Synchronized fun install() {
        if (registered) return
        RelayPagedSources.register("notifications", object : RelayPagedSources.Reader {
            override val domain = V2Domain.NOTIFICATIONS
            override fun authorize(context: Context, query: Map<String, Any?>) {
                check(query.isEmpty()) { "invalid" }
                check(ProductPermissions.hasNotificationAccess(context)) { "permission" }
                check(RelayNotificationListenerService.isConnected()) { "unavailable" }
                NotificationSensitiveAccess.prepareRead(context)
            }
            override fun freeze(context: Context, query: Map<String, Any?>, read: RelayPageRead): List<Map<String, Any?>> =
                RelayNotificationListenerService.freeze().map { (item, actions) ->
                    read.check(); V2JSON.parse(encode(item, actions, true).toString().toByteArray())
                }
        })
        registered = true
    }

    @Synchronized fun read(fieldsV2: Boolean = false, paging: Boolean = false): JSONObject {
        ProductReadMetrics.notificationSnapshots.incrementAndGet()
        val snapshot = RelayNotificationListenerService.snapshot()
        val items = JSONArray()
        var bytes = 0
        for ((notification, actions) in snapshot.orEmpty().take(200)) {
            val next = encode(notification, actions, fieldsV2)
            bytes += next.toString().toByteArray().size
            if (bytes > 680_000) {
                check(fieldsV2) { "size" }
                break
            }
            items.put(next)
        }
        val connected = snapshot != null && RelayNotificationListenerService.isConnected()
        return JSONObject().put("permissionGranted", connected)
            .put("notifications", if (connected) items else JSONArray())
            .put("sourceSession", sourceSession).put("sequence", ++sequence).apply {
                if (fieldsV2) {
                    put("listenerHealth", NotificationListenerHealth.state.wire)
                    put("complete", false)
                    put("pagingAvailable", paging)
                }
            }
    }

    internal fun encode(n: NotificationPreview, actions: JSONArray, fieldsV2: Boolean): JSONObject =
        encode(n, actions, fieldsV2, NotificationPrivacySettings.hidden, NotificationPrivacySettings.forcedHidden)

    internal fun retained(n: NotificationPreview): JSONObject =
        encode(n.copy(hasExpandedContent = false, canDismiss = false, canDismissAll = false), JSONArray(), true, false, false)

    private fun encode(n: NotificationPreview, actions: JSONArray, fieldsV2: Boolean, hide: Boolean, forced: Boolean): JSONObject {
        require(n.key.isNotEmpty()) { "size" }
        check(n.fieldsV2?.localOnly != true) { "permission" }
        val private = n.fieldsV2?.visibility != V2Visibility.PUBLIC
        val safe = n.fieldsV2?.takeIf { it.visibility == V2Visibility.PRIVATE }?.publicVersion
        val title = if ((!fieldsV2 || hide) && private) safe?.title ?: if (hide) n.appName else "" else n.title
        val body = if ((!fieldsV2 || hide) && private) safe?.body.orEmpty() else n.body
        val visibleActions = if (forced) JSONArray() else if (private && (!fieldsV2 || hide)) JSONArray().apply {
            for (i in 0 until actions.length()) {
                val action = actions.getJSONObject(i)
                if (action.optString("kind") != "action") put(action)
            }
        } else actions
        return JSONObject().put("id", NotificationWireIdentity.encode(n.key)).put("packageName", n.appPackage.take(255)).put("appName", n.appName.take(200))
            .put("title", title).put("body", body).put("postedAtEpochMilliseconds", n.postedAtEpochMilliseconds)
            .put("isClearable", n.isClearable).put("canDismiss", n.canDismiss).put("canDismissAll", n.canDismissAll)
            .put("hasExpandedContent", n.hasExpandedContent && !(forced || hide && private)).put("isOngoing", n.isOngoing)
            .put("usesChronometer", n.usesChronometer).put("actions", visibleActions).apply {
                n.sourceProfileID?.let { put("sourceProfileID", it) }
                n.sourceIsCurrentProfile?.let { put("sourceIsCurrentProfile", it) }
                if (n.hiddenByAndroid) put("hiddenByAndroid", true)
                if (fieldsV2) { put("fieldsV2", n.fieldsV2?.let { field -> JSONObject((if (forced || hide && private) field.copy(imageStatus = V2ImageStatus.RESTRICTED,
                    publicVersion = field.publicVersion.takeIf { field.visibility == V2Visibility.PRIVATE }) else field).toMap()) }); put("groupAlertBehavior", n.groupAlertBehavior) }
            }
    }
}
