package local.androidrelay.companion.sharing

enum class ShareFileRoute { ORIGINAL_FILE, MAC_CLIPBOARD }
object ShareFileRoutes {
    fun resolveMime(resolved: String?, declared: String?): String = resolved?.takeIf { it.isNotBlank() && '*' !in it } ?: declared ?: "application/octet-stream"
    fun choices(mimeTypes: List<String>, clipboard: Boolean, files: Boolean, photos: Boolean): List<ShareFileRoute> {
        val result = mutableListOf<ShareFileRoute>()
        if (mimeTypes.isNotEmpty() && (files || (photos && mimeTypes.all { PhotosMimePolicy.supports(it) }))) result += ShareFileRoute.ORIGINAL_FILE
        if (mimeTypes.size == 1 && clipboard && mimeTypes.single() in setOf("image/png", "image/jpeg", "image/webp", "image/gif")) result += ShareFileRoute.MAC_CLIPBOARD
        return result
    }
}
