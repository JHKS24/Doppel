package local.androidrelay.companion.notifications

import local.androidrelay.companion.protocolv2.*

internal object NotificationPrivacyPolicy {
    fun fullDetail(visibility: V2Visibility?, hide: Boolean, allowSensitive: Boolean, forced: Boolean = false) =
        !forced && (visibility == V2Visibility.PUBLIC || (!hide && allowSensitive))
    fun explicitDetail(parameters: Map<String, Any?>): Boolean {
        if (!parameters.containsKey("allowSensitiveContent")) return false
        require(parameters["allowSensitiveContent"] is Boolean) { "invalid" }
        return parameters["allowSensitiveContent"] == true
    }
    fun row(value: Map<String, Any?>, forced: Boolean = false): Map<String, Any?> {
        val fields = value["fieldsV2"] as? Map<*, *>
        val visibility = fields?.get("visibility")
        if (!forced && visibility == "public") return value
        val public = if (visibility == "private") fields["publicVersion"] as? Map<*, *> else null
        val title = if (visibility == "public") value["title"] else public?.get("title") ?: value["appName"] ?: ""
        val body = if (visibility == "public") value["body"] else public?.get("body") ?: ""
        val actions = mapOf("actions" to if (forced) emptyList<Any>() else
            (value["actions"] as? List<*>)?.filter { (it as? Map<*, *>)?.get("kind") != "action" }.orEmpty())
        val safeFields = if (fields != null) mapOf("fieldsV2" to
            ((if (visibility == "private") fields else fields - "publicVersion") + ("imageStatus" to "restricted"))) else emptyMap()
        return value - "ownReply" + mapOf("title" to title, "body" to body, "hasExpandedContent" to false, "contentHidden" to true) + actions + safeFields
    }
    fun payload(value: Map<String, Any?>, forced: Boolean = false): Map<String, Any?> = when {
        value["type"] == "notificationRetentionPage" -> value + ("items" to (value["items"] as List<*>).map { item ->
            val entry = v2Object(item)
            val source = V2JSON.parse(v2String(entry["payloadJSON"]).toByteArray(Charsets.UTF_8))
            val projected = String(V2JSON.encodeObject(row(source, forced)), Charsets.UTF_8)
            val digest = NotificationRetentionStore.sha(projected)
            entry + mapOf("payloadJSON" to projected, "contentSHA256" to digest,
                "acknowledged" to (entry["acknowledged"] == true && entry["contentSHA256"] == digest)) +
                if (forced) mapOf("actions" to emptyList<Any>(), "actionState" to "unavailable") else emptyMap()
        })
        value["type"] == "snapshot" && v2Object(value["observation"])["domain"] == "notifications" -> value + ("payload" to payload(v2Object(value["payload"]), forced))
        value["type"] == "page" && v2Object(value["observation"])["domain"] == "notifications" -> value +
            ("items" to (value["items"] as List<*>).map { row(v2Object(it), forced) })
        value["notifications"] is List<*> -> value + ("notifications" to (value["notifications"] as List<*>).map { row(v2Object(it), forced) })
        value["body"] is String && value["png"] is String -> if (!forced && value["sourceVisibility"] == "public") value else value +
            mapOf("body" to (when (value["sourceVisibility"]) { "public" -> value["body"]; "private" -> value["publicBody"] ?: ""; else -> "" }),
                "png" to "", "publicBody" to (if (value["sourceVisibility"] == "private") value["publicBody"] ?: "" else ""), "imageStatus" to "restricted")
        else -> value
    }
    fun requiresGate(bytes: ByteArray, kind: V2RecordKind): Boolean = when (kind) {
        V2RecordKind.SNAPSHOT -> (V2JSON.decode("Snapshot", bytes) as V2Snapshot).observation.domain == V2Domain.NOTIFICATIONS
        V2RecordKind.PRODUCT_REPLY -> (V2JSON.decode("ProductReply", bytes) as V2ProductReply).result?.let { value ->
            value["type"] == "notificationRetentionPage" || value["notifications"] is List<*> || (value["body"] is String && value["png"] is String) ||
                (value["type"] in listOf("snapshot", "page") && v2Object(value["observation"])["domain"] == "notifications")
        } ?: false
        else -> false
    }
    fun queued(bytes: ByteArray, kind: V2RecordKind, hide: Boolean, forced: Boolean = false): ByteArray {
        if (!hide && !forced) return bytes
        return when (kind) {
            V2RecordKind.SNAPSHOT -> {
                val value = V2JSON.decode("Snapshot", bytes) as V2Snapshot
                if (value.observation.domain != V2Domain.NOTIFICATIONS) bytes else V2JSON.encode(value.copy(payload = payload(value.payload, forced)))
            }
            V2RecordKind.PRODUCT_REPLY -> {
                val value = V2JSON.decode("ProductReply", bytes) as V2ProductReply
                value.result?.let { V2JSON.encode(value.copy(result = payload(it, forced))) } ?: bytes
            }
            else -> bytes
        }
    }
}
