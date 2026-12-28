package local.androidrelay.companion.product.send

import android.content.ContentUris
import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import android.provider.MediaStore
import local.androidrelay.companion.UiText
import local.androidrelay.companion.sharing.PhoneVolumes
import local.androidrelay.companion.sharing.RecentPhotoTimeline
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

internal data class PhotoItem(val id: Long, val at: Long, val album: Long, val modified: Long = 0) {
    val uri: Uri get() = uri(id)

    companion object {
        fun uri(id: Long): Uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)

        fun selectionId(uri: String): Long? = uri.substringAfterLast('/').toLongOrNull()
            ?.takeIf { uri == "content://media/external/images/media/$it" }
    }
}

internal fun List<PhotoItem>.photoIds() = LongArray(size) { this[it].id }

internal data class PhotoAlbum(val id: Long, val name: String, val count: Int)

internal class PhotoLibrary(val photos: List<PhotoItem>, val albums: List<PhotoAlbum>) {
    fun ordered(ids: List<Long>): List<PhotoItem> {
        if (ids.isEmpty()) return emptyList()
        val wanted = ids.toHashSet()
        val byId = photos.asSequence().filter { it.id in wanted }.associateBy { it.id }
        return ids.mapNotNull(byId::get)
    }

    fun of(album: Long?) = if (album == null) photos else photos.filter { it.album == album }

    companion object {
        fun read(context: Context, cancel: CancellationSignal): PhotoLibrary {
            val names = HashMap<Long, String>()
            val paths = HashMap<Long, String>()
            val photos = ArrayList<PhotoItem>()
            val columns = arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DATE_TAKEN, MediaStore.Images.Media.DATE_ADDED,
                MediaStore.Images.Media.BUCKET_ID, MediaStore.Images.Media.BUCKET_DISPLAY_NAME, MediaStore.Images.Media.DATE_MODIFIED,
                MediaStore.Images.Media.VOLUME_NAME, MediaStore.Images.Media.RELATIVE_PATH)
            val volumes = PhoneVolumes.of(context)
            val cursor = checkNotNull(context.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, columns, null, null, null, cancel))
            cursor.use {
                while (it.moveToNext()) {
                    cancel.throwIfCanceled()
                    val album = it.getLong(3)
                    if (album !in names) {
                        val volume = it.getString(6)
                        names[album] = volumes.album(volume, it.getString(4).orEmpty().trim()).ifEmpty { UiText.text("내장 저장 공간") }
                        val path = it.getString(7).orEmpty().trim('/')
                        if (path.isNotEmpty()) paths[album] = volumes.album(volume, path)
                    }
                    photos += PhotoItem(it.getLong(0), RecentPhotoTimeline.timestamp(it.getLong(1), it.getLong(2)), album, it.getLong(5))
                }
            }
            return of(photos, names, paths)
        }

        fun of(photos: List<PhotoItem>, names: Map<Long, String>, paths: Map<Long, String> = emptyMap()): PhotoLibrary {
            val newest = photos.sortedWith(compareByDescending<PhotoItem> { it.at }.thenByDescending { it.id })
            val counts = LinkedHashMap<Long, Int>()
            newest.forEach { counts.merge(it.album, 1, Int::plus) }
            val occurrences = names.values.groupingBy { it }.eachCount()
            return PhotoLibrary(newest, counts.map { (id, count) ->
                val name = names[id].orEmpty()
                PhotoAlbum(id, if (occurrences[name] == 1) name else paths[id] ?: name, count)
            })
        }
    }
}

internal sealed interface PhotoLine {
    data class Day(val day: LocalDate) : PhotoLine
    data class Row(val start: Int, val count: Int, val last: Boolean) : PhotoLine

    companion object {
        fun lay(photos: List<PhotoItem>, columns: Int, zone: ZoneId): List<PhotoLine> {
            val lines = ArrayList<PhotoLine>()
            var start = 0
            while (start < photos.size) {
                val day = dayOf(photos[start].at, zone)
                var end = start + 1
                while (end < photos.size && dayOf(photos[end].at, zone) == day) end++
                lines += Day(day)
                for (at in start until end step columns) lines += Row(at, minOf(columns, end - at), at + columns >= end)
                start = end
            }
            return lines
        }

        fun dayOf(at: Long, zone: ZoneId): LocalDate = Instant.ofEpochMilli(at).atZone(zone).toLocalDate()
    }
}
