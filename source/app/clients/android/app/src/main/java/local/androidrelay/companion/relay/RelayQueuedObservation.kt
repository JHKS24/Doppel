package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*

internal object RelayQueuedObservation {
    class Prepared(val bytes: ByteArray, private val kind: V2RecordKind, private val rowBase: String? = null,
        private val parse: (ByteArray) -> Map<String, Any?> = V2JSON::parse) {
        private val schema = when (kind) {
            V2RecordKind.SNAPSHOT -> "Snapshot"
            V2RecordKind.EVENT -> "Event"
            V2RecordKind.PRODUCT_REPLY -> "ProductReply"
            else -> null
        }
        private val value = schema?.let { parse(bytes).also { value -> V2FixtureCodec.decode(it, value) } }
        val requestID: String? get() = value?.get("requestID") as? String
        val requiresGate: Boolean get() = value?.let { value ->
            val payload = if (kind == V2RecordKind.PRODUCT_REPLY) value["result"]?.let(::v2Object) else value
            payload != null && (payload["type"] == "notificationRetentionPage" || payload["notifications"] is List<*> ||
                payload["body"] is String && payload["png"] is String ||
                payload["type"] in listOf("snapshot", "page") && v2Object(payload["observation"])["domain"] == "notifications")
        } ?: false
        val primarySensitive: Boolean get() = kind == V2RecordKind.SNAPSHOT &&
            value?.get("observation")?.let(::v2Object)?.get("domain") == "clipboard"

        fun encode(queuedMs: Long, hide: Boolean, forced: Boolean, selected: Boolean = true,
            requiresPrimary: Boolean = false, deltas: RelayReadDeltas? = null): ByteArray {
            require(queuedMs >= 0)
            var result = value ?: return bytes
            if (!selected && requiresPrimary && result["ok"] == true) return V2JSON.encode(
                V2ProductReply(requestID = v2String(result["requestID"]), ok = false, code = V2ErrorCode.PERMISSION))
            fun age(value: Map<String, Any?>): Map<String, Any?> {
                val observation = V2Observation.fromMap(v2Object(value["observation"]))
                return value + ("observation" to observation.copy(ageAtSendMs = Math.addExact(observation.ageAtSendMs, queuedMs)).toMap())
            }
            val privacy = local.androidrelay.companion.notifications.NotificationPrivacyPolicy
            if (kind == V2RecordKind.SNAPSHOT || kind == V2RecordKind.EVENT) {
                result = age(result)
                if (!selected && primarySensitive) result = result + ("payload" to emptyMap<String, Any?>())
                else if (kind == V2RecordKind.SNAPSHOT && (hide || forced || !selected)) result = privacy.payload(result, forced || !selected)
                if (kind == V2RecordKind.SNAPSHOT && deltas != null) {
                    result = when (v2Object(result["observation"])["domain"]) {
                        "device" -> deltas.status(V2Snapshot.fromMap(result)).toMap()
                        "notifications" -> deltas.notifications.project(result, null, push = true)
                        else -> result
                    }
                }
            } else if (kind == V2RecordKind.PRODUCT_REPLY) result["result"]?.let { raw ->
                var payload = v2Object(raw)
                if (hide || forced || !selected) payload = privacy.payload(payload, forced || !selected)
                if (payload["type"] in listOf("snapshot", "page")) {
                    payload = age(payload)
                    if (deltas != null) payload = deltas.wireReply(payload, rowBase)
                }
                result = result + ("result" to payload)
            }
            return V2JSON.encodeObject(result)
        }
    }
    fun age(bytes: ByteArray, kind: V2RecordKind, queuedMs: Long): ByteArray = Prepared(bytes, kind).encode(queuedMs,
        local.androidrelay.companion.notifications.NotificationPrivacySettings.hidden,
        local.androidrelay.companion.notifications.NotificationPrivacySettings.forcedHidden)
}
