package local.androidrelay.companion.notifications

import org.json.JSONArray
import org.json.JSONObject

internal object NotificationRetentionPage {
    fun encode(store: NotificationRetentionStore, profile: String, limit: Int, cursor: String?,
               project: (String) -> String): JSONObject {
        val (rows, next) = store.page(limit, cursor)
        val values = rows.map { row ->
            val payload = project(row.payload)
            val hash = NotificationRetentionStore.sha(payload)
            JSONObject().put("retainedID", row.id).put("recordRevision", "1").put("sequence", row.sequence.toString())
                .put("sourceEpoch", row.sourceEpoch).put("logicalRevision", row.logicalRevision)
                .put("payloadJSON", payload).put("contentSHA256", hash).put("retainedAtMs", row.at)
                .put("suppressionState", row.suppression).put("acknowledged", row.acknowledgedHash == hash)
                .put("actionState", "unavailable")
                .put("actions", JSONArray())
        }
        return JSONObject().put("type", "notificationRetentionPage").put("version", 1).put("sourceProfileID", profile)
            .put("archiveEpoch", store.epoch).put("archiveRevision", store.archiveRevision())
            .put("archiveSequence", store.sequence())
            .put("complete", next == null).put("nextCursor", next ?: JSONObject.NULL).put("items", JSONArray(values))
    }
}
