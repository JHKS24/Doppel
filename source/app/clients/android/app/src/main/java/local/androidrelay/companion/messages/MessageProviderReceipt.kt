package local.androidrelay.companion.messages

import org.json.JSONObject

internal object MessageProviderReceipt {
    fun row(uri: String?, authority: String): String? = runCatching {
        val value = java.net.URI(uri ?: return null)
        value.takeIf { it.scheme == "content" && it.authority == authority && it.query == null && it.fragment == null }
            ?.path?.substringAfterLast('/')?.takeIf { it.matches(Regex("[0-9]{1,18}")) }
    }.getOrNull()
    fun bind(receipt: JSONObject, providerID: String?) {
        if (providerID == null || !providerID.matches(Regex("[0-9]{1,18}")) || receipt.optBoolean("providerIDConflict")) return
        val previous = receipt.optString("providerID")
        if (previous.isNotEmpty() && previous != providerID) {
            receipt.remove("providerID"); receipt.put("providerIDConflict", true)
        } else receipt.put("providerID", providerID)
    }
}
