package local.androidrelay.companion.sharing

import org.json.JSONObject

internal data class OutgoingOrigin(val order: String? = null, val index: Int = 0, val photo: PhotoNumber? = null, val source: RequestedSource? = null) {
    val told get() = order != null || photo != null

    fun json(): JSONObject = JSONObject().put("order", order).put("index", index).put("photo", photo?.id).put("modified", photo?.modified)
        .put("source", source?.json())

    companion object {
        fun parse(row: JSONObject) = OutgoingOrigin(row.optString("order").ifEmpty { null }, row.optInt("index"),
            if (row.has("photo")) PhotoNumber(row.getLong("photo"), row.getLong("modified")) else null,
            row.optJSONObject("source")?.let { RequestedSource.parse(it.toString()) })
    }
}
