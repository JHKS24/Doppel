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
                frozen(RelayNotificationListenerService.freeze(), read::check)
        })
        registered = true
    }

    internal fun frozen(values: List<Pair<NotificationPreview, JSONArray>>, check: () -> Unit = {}): List<Map<String, Any?>> {
        val rows = values.map { (item, actions) -> check(); ProductJSON.objectValue(encode(item, actions, true)) }
        val sizes = rows.map { V2JSON.encodeObject(it).size }
        return object : RelayFrozenPageItems() {
            override val size = rows.size
            override val retainedBytes = sizes.sum()
            override fun get(index: Int) = rows[index]
            override fun minimumEncodedBytes(index: Int) = sizes[index]
        }
    }

    fun read(fieldsV2: Boolean = false, paging: Boolean = false): JSONObject {
        ProductReadMetrics.notificationSnapshots.incrementAndGet()
        val snapshot = RelayNotificationListenerService.snapshot()
        return summary(snapshot?.first, snapshot?.second == true,
            snapshot != null && RelayNotificationListenerService.isConnected(), fieldsV2, paging)
    }

    @Synchronized internal fun summary(snapshot: List<Pair<NotificationPreview, JSONArray>>?, whole: Boolean,
        connected: Boolean, fieldsV2: Boolean, paging: Boolean): JSONObject {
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
        return JSONObject().put("permissionGranted", connected)
            .put("notifications", if (connected) items else JSONArray())
            .put("sourceSession", sourceSession).put("sequence", ++sequence).apply {
                if (fieldsV2) {
                    put("listenerHealth", NotificationListenerHealth.state.wire)
                    put("complete", connected && whole && items.length() == snapshot?.size)
                    put("pagingAvailable", paging)
                }
            }
    }

    internal fun encode(n: NotificationPreview, actions: JSONArray, fieldsV2: Boolean): JSONObject =
        encode(n, actions, fieldsV2, NotificationPrivacySettings.hidden, NotificationPrivacySettings.forcedHidden)

    internal fun retained(n: NotificationPreview, actions: JSONArray = JSONArray()): JSONObject {
        val reply = (0 until actions.length()).any { actions.getJSONObject(it).optString("kind") == "reply" }
        return encode(n.copy(hasExpandedContent = false, canDismiss = false, canDismissAll = false,
            category = if (reply) "msg" else n.category), JSONArray(), true, false, false)
    }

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
                n.sourceProfileKind?.let { put("sourceProfileKind", it) }
                n.category?.let { put("category", it) }
                if (n.hasMessages) put("hasMessages", true)
                n.appPart?.let { put("appPart", it) }
                if (n.hasMediaSession) put("hasMediaSession", true)
                if (n.hiddenByAndroid) put("hiddenByAndroid", true)
                val contentHidden = forced || (!fieldsV2 || hide) && private
                if (fieldsV2 && (private || forced)) put("contentHidden", contentHidden)
                if (!contentHidden) n.ownReply?.let { put("ownReply", it) }
                n.incomingRevision?.let { put("incomingRevision", it) }
                if (fieldsV2) { put("fieldsV2", n.fieldsV2?.let { field -> JSONObject((if (forced || hide && private) field.copy(imageStatus = V2ImageStatus.RESTRICTED,
                    publicVersion = field.publicVersion.takeIf { field.visibility == V2Visibility.PRIVATE }) else field).toMap()) }); put("groupAlertBehavior", n.groupAlertBehavior) }
            }
    }
}
