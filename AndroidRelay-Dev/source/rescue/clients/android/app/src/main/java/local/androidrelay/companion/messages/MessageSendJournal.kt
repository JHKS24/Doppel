package local.androidrelay.companion.messages

import org.json.JSONObject
import java.util.UUID

class MessageSendJournal(
    private val read: (String) -> String?,
    private val write: (String, String) -> Unit,
) {
    @Synchronized fun receipt(id: String): JSONObject {
        UUID.fromString(id)
        return read(id)?.let(::JSONObject) ?: JSONObject().put("id", id).put("offset", 0).put("state", "unknown")
    }
    @Synchronized fun submit(id: String, total: Int, subscription: Int, invoke: () -> Unit): JSONObject {
        UUID.fromString(id)
        read(id)?.let { return JSONObject(it) }
        require(total in 1..255) { "size" }
        val value = JSONObject().put("id", id).put("offset", 0).put("parts", total)
            .put("actualSubscriptionID", subscription).put("state", "queued").put("journalVersion", 2)
        save(id, value)
        try { invoke() }
        catch (_: Exception) {
            save(id, receipt(id).put("state", "unknown"))
        }
        return receipt(id)
    }
    @Synchronized fun result(id: String, part: Int, delivery: Boolean, ok: Boolean, providerID: String? = null) {
        if (read(id) == null) return
        val r = receipt(id); val total = r.optInt("parts")
        if (part !in 0 until total) return
        MessageProviderReceipt.bind(r, providerID)
        val key = (if (delivery) "delivered_" else "sent_") + part
        if (!r.optBoolean(key)) r.put(key, ok)
        if (delivery && ok) r.put("sent_$part", true)
        val sent = (0 until total).count { r.optBoolean("sent_$it") }
        val delivered = (0 until total).count { r.optBoolean("delivered_$it") }
        val finished = (0 until total).count { r.has("sent_$it") }
        val state = when {
            delivered == total -> "delivered"
            sent == total -> "sent"
            finished == total && sent > 0 -> "partial"
            finished == total -> "failed"
            else -> "queued"
        }
        save(id, r.put("state", state))
    }
    private fun save(id: String, value: JSONObject) = write(id, value.toString())
}
