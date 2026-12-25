package local.androidrelay.companion.sharing

import org.json.JSONObject

data class SharedFileManifest(
    val transferID: String,
    val name: String,
    val byteCount: Long,
    val sha256: String,
    val mimeType: String,
    internal val requestedBy: String? = null,
    internal val requestedMac: String? = null,
) {
    init {
        SharingValidation.id(transferID)
        SharingValidation.name(name)
        SharingValidation.hash(sha256)
        require(byteCount >= 0)
        require(mimeType.isNotEmpty() && mimeType.toByteArray(Charsets.UTF_8).size <= 255 && '\n' !in mimeType && '\r' !in mimeType)
    }

    fun json(): JSONObject = JSONObject()
        .put("schemaVersion", SharingValidation.SCHEMA_VERSION)
        .put("transferID", transferID).put("name", name).put("byteCount", byteCount)
        .put("sha256", sha256).put("mimeType", mimeType)

    companion object {
        fun parse(json: JSONObject): SharedFileManifest {
            require(json.getInt("schemaVersion") == SharingValidation.SCHEMA_VERSION)
            return SharedFileManifest(
                SharingValidation.id(json.getString("transferID")), json.getString("name"),
                json.getLong("byteCount"), json.getString("sha256"), json.getString("mimeType"),
                json.optString("requestedBy").takeIf { it.isNotEmpty() },
                json.optString("requestedMac").takeIf { it.isNotEmpty() },
            )
        }
    }
}
