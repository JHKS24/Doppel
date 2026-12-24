package local.androidrelay.companion.sharing

enum class ShareFileRoute { ORIGINAL_FILE, MAC_CLIPBOARD }
object ShareFileRoutes {
    internal fun filesOnly(clipboard: Boolean, files: Boolean, photos: Boolean, sensitive: Boolean) =
        files && !photos && !clipboard && !sensitive

    fun resolveMime(resolved: String?, declared: String?): String = resolved?.takeIf { it.isNotBlank() && '*' !in it } ?: declared ?: "application/octet-stream"
    fun feature(types: List<String>, files: Boolean, photos: Boolean) =
        if (photos && (!files || types.all { it.startsWith("image/") && PhotosMimePolicy.supports(it) })) "photos" else SharingPreferences.FILES
    fun choices(mimeTypes: List<String>, clipboard: Boolean, files: Boolean, photos: Boolean, sensitive: Boolean = false): List<ShareFileRoute> {
        val result = mutableListOf<ShareFileRoute>()
        if (!sensitive && mimeTypes.isNotEmpty() && (files || (photos && mimeTypes.all { PhotosMimePolicy.supports(it) }))) result += ShareFileRoute.ORIGINAL_FILE
        if (mimeTypes.size == 1 && clipboard && mimeTypes.single() in setOf("image/png", "image/jpeg", "image/webp", "image/gif")) result += ShareFileRoute.MAC_CLIPBOARD
        return result
    }
}
