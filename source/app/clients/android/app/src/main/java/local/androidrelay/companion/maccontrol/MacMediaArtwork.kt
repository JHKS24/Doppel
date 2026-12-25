package local.androidrelay.companion.maccontrol

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.util.Base64
import org.json.JSONArray
import org.json.JSONObject

enum class MacArtworkSize(val pixels: Int) { HOME(96), PLAYER(600) }

private const val MAX_COVERS = 8
private const val BYTE_LIMIT = 120_000
private val artworkID = Regex("[0-9a-f]{64}")

data class MacArtworkRequest(val pixels: Int, val cached: List<String>) {
    fun valid() = MacArtworkSize.entries.any { it.pixels == pixels } && cached.size <= MAX_COVERS &&
        cached.distinct().size == cached.size && cached.all(artworkID::matches)
    fun json(): JSONObject = JSONObject().put("pixels", pixels).put("cached", JSONArray(cached))
    override fun toString() = "MacArtworkRequest($pixels)"
}

class MacMediaArtwork private constructor(val id: String, val pixels: Int, internal val jpeg: ByteArray?) {
    override fun toString() = "MacMediaArtwork($pixels)"
    internal fun reference() = if (jpeg == null) this else MacMediaArtwork(id, pixels, null)

    internal fun decode(): Bitmap? {
        val bytes = jpeg ?: return null
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        if (options.outMimeType != "image/jpeg" || options.outWidth !in 1..pixels || options.outHeight !in 1..pixels) return null
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
    }

    companion object {
        internal fun parse(value: JSONObject): MacMediaArtwork {
            require(value.keys().asSequence().all { it == "id" || it == "pixels" || it == "jpeg" })
            val id = value.get("id") as String
            val pixels = value.get("pixels") as Int
            require(artworkID.matches(id) && MacArtworkSize.entries.any { it.pixels == pixels })
            val bytes = if (value.has("jpeg")) {
                val encoded = value.get("jpeg") as String
                require(encoded.length <= 160_000)
                Base64.getDecoder().decode(encoded).also {
                    require(it.size in 4 until BYTE_LIMIT && it[0] == 0xff.toByte() && it[1] == 0xd8.toByte() &&
                        it[it.lastIndex - 1] == 0xff.toByte() && it.last() == 0xd9.toByte())
                }
            } else null
            return MacMediaArtwork(id, pixels, bytes)
        }
    }
}

internal class MacArtworkCache<T : Any> {
    private class Cover<T>(val pixels: Int, val image: T)
    private val covers = LinkedHashMap<String, Cover<T>>(MAX_COVERS, 0.75f, true)

    fun request(size: MacArtworkSize, supported: Boolean): MacArtworkRequest? {
        if (!supported) return null
        return MacArtworkRequest(size.pixels, covers.filterValues { it.pixels >= size.pixels }.keys.toList())
    }

    fun store(artwork: MacMediaArtwork, image: T?) {
        if (image == null || (covers[artwork.id]?.pixels ?: 0) >= artwork.pixels) return
        covers[artwork.id] = Cover(artwork.pixels, image)
        if (covers.size > MAX_COVERS) covers.remove(covers.keys.first())
    }

    operator fun get(id: String): T? = covers[id]?.image
    fun clear() = covers.clear()
}

internal fun <T : Any> MacControlReply.acceptArtwork(request: MacArtworkRequest?, cache: MacArtworkCache<T>, image: T?): MacControlReply? {
    val players = state?.mediaPlayers?.value ?: return this
    val cover = players.firstNotNullOfOrNull { it.artwork } ?: return this
    if (!ok || request == null || request.pixels != cover.pixels) return null
    if (cover.jpeg == null && cover.id !in request.cached) return null
    cache.store(cover, image)
    val rows = players.map { player -> if (player.artwork == null) player else player.copy(artwork = cover.reference()) }
    return copy(state = state.copy(mediaPlayers = MacControlField(true, rows)))
}
