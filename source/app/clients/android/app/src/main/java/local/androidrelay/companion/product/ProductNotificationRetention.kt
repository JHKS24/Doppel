package local.androidrelay.companion.product

import android.content.Context
import local.androidrelay.companion.notifications.*
import local.androidrelay.companion.relay.RelayConfigurationStore
import org.json.JSONObject

internal object ProductNotificationRetention {
    const val CAPABILITY = "notificationRetentionV1"
    val actions = setOf("notificationProfileGet", "notificationPolicyGet", "notificationPolicySet", "notificationRetainedList",
        "notificationRetainedAck", "notificationRetainedDelete")
    fun execute(context: Context, action: String, parameters: Map<String, Any?>, pairing: String,
        current: () -> Boolean, authorize: () -> Unit, cost: ContentReadCost = ContentReadCost.UNKNOWN): JSONObject {
        fun authorized() {
            authorize(); check(current()) { "permission" }
            if (action == "notificationPolicySet") check(RelayConfigurationStore.load(context)?.pairingID == pairing) { "permission" }
        }
        authorized()
        val p = parameters.mapValues { (_, value) -> value as? String ?: error("invalid") }
        val allowed = when (action) {
            "notificationProfileGet" -> emptySet()
            "notificationPolicyGet" -> setOf("sourceProfileID", "packageName")
            "notificationPolicySet" -> setOf("sourceProfileID", "packageName", "mode", "expectedRevision", "activationID")
            "notificationRetainedList" -> setOf("sourceProfileID", "limit", "cursor")
            "notificationRetainedAck" -> setOf("sourceProfileID", "archiveEpoch", "retainedID", "recordRevision", "contentSHA256")
            "notificationRetainedDelete" -> setOf("sourceProfileID", "archiveEpoch", "retainedID", "recordRevision")
            else -> error("unsupported")
        }
        require(p.keys.all { it in allowed }) { "invalid" }
        fun field(name: String) = p[name] ?: error("invalid")
        if (action == "notificationProfileGet") return NotificationRetention.profileResult(context, pairing).also { authorized() }
        val scope = NotificationRetention.scope(context, pairing, field("sourceProfileID"))
        fun notificationAccess() {
            authorized()
            check(ProductSettings(context).allows("notifications") && ProductPermissions.hasNotificationAccess(context)) { "permission" }
        }
        if (action.startsWith("notificationRetained") && action != "notificationRetainedList") {
            check(field("archiveEpoch") == scope.store.epoch) { "stale_action" }
            scope.store.row(field("retainedID"), field("recordRevision"))
        }
        val result = when (action) {
            "notificationPolicyGet" -> NotificationRetention.policyResult(context, scope, field("packageName"))
            "notificationPolicySet" -> {
                val mode = field("mode")
                if (mode == "macOnly") {
                    notificationAccess(); check(RelayNotificationListenerService.isConnected()) { "unavailable" }
                    scope.recoverStorage()
                    check(scope.failure == null) { "unavailable" }
                }
                authorized()
                val grant = ProductSettings(context).notificationRetentionGrantGeneration
                scope.store.setPolicy(field("packageName"), mode, field("expectedRevision"), field("activationID"), grant) {
                    authorized(); check(ProductSettings(context).notificationRetentionGrantGeneration == grant) { "permission" }; if (mode == "macOnly") notificationAccess()
                }
                scope.generation.incrementAndGet()
                NotificationRetention.policyChanged()
                NotificationRetention.policyResult(context, scope, field("packageName"))
            }
            "notificationRetainedList" -> {
                notificationAccess()
                check(cost == ContentReadCost.LOCAL || !ProductSettings(context).notificationUpdatesPaused) { "permission" }
                val limit = NotificationRetentionStore.decimal(field("limit")); require(limit in 1..50) { "invalid" }
                NotificationRetention.page(context, scope, limit.toInt(), p["cursor"])
            }
            "notificationRetainedAck" -> {
                notificationAccess(); NotificationSensitiveAccess.prepareRead(context)
                scope.store.acknowledge(field("retainedID"), field("contentSHA256"), NotificationRetention::project)
                receipt(field("retainedID"), "acknowledged")
            }
            "notificationRetainedDelete" -> {
                authorized(); val deleted = scope.store.delete(field("retainedID"))
                if (scope.failure == "storageFull") scope.failure = null
                receipt(field("retainedID"), if (deleted) "deleted" else "alreadyDeleted")
            }
            else -> error("unsupported")
        }
        authorized()
        return result
    }
    private fun receipt(id: String, state: String) = JSONObject().put("type", "notificationRetentionReceipt")
        .put("retainedID", id).put("recordRevision", "1").put("state", state)
}
