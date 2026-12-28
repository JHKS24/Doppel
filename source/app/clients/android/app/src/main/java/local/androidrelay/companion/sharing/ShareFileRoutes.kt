package local.androidrelay.companion.sharing

enum class ShareFileRoute { ORIGINAL_FILE, MAC_CLIPBOARD }
object ShareFileRoutes {
    internal fun filesOnly(clipboard: Boolean, files: Boolean, photos: Boolean, sensitive: Boolean) =
        files && !photos && !clipboard && !sensitive

    fun resolveMime(resolved: String?, declared: String?): String = resolved?.takeIf { it.isNotBlank() && '*' !in it } ?: declared ?: "application/octet-stream"
    fun feature(types: List<String>, files: Boolean, photos: Boolean) =
        if (photos && (!files || types.all { it.startsWith("image/") && PhotosMimePolicy.supports(it) })) "photos" else SharingPreferences.FILES
    internal fun <T> originals(items: List<T>, types: List<String>, files: Boolean) =
        if (files) items to types else items.zip(types).filter { PhotosMimePolicy.supports(it.second) }.unzip()

    fun choices(mimeTypes: List<String>, clipboard: Boolean, files: Boolean, photos: Boolean, sensitive: Boolean = false): List<ShareFileRoute> {
        val result = mutableListOf<ShareFileRoute>()
        if (!sensitive && mimeTypes.any { files || photos && PhotosMimePolicy.supports(it) }) result += ShareFileRoute.ORIGINAL_FILE
        if (mimeTypes.size == 1 && clipboard && mimeTypes.single() in setOf("image/png", "image/jpeg", "image/webp", "image/gif")) result += ShareFileRoute.MAC_CLIPBOARD
        return result
    }
}
