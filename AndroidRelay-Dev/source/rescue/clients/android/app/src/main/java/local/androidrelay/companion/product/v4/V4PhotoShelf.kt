package local.androidrelay.companion.product.v4

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.provider.MediaStore
import local.androidrelay.companion.product.send.PhotoItem
import local.androidrelay.companion.sharing.RecentPhotoTimeline
import java.util.concurrent.Executors

internal class V4PhotoPages {
    enum class News { SAME, MORE, NEW }

    var photos: List<PhotoItem> = emptyList()
        private set
    var ready = false
        private set
    var ended = false
        private set

    fun take(from: Int, count: Int, page: List<PhotoItem>?): Boolean {
        if (page == null) return false
        photos = if (from == 0) page else join(photos, page)
        ended = page.size < count
        ready = true
        return true
    }

    fun clear() {
        photos = emptyList()
        ready = false
        ended = false
    }

    companion object {
        fun news(have: List<PhotoItem>, next: List<PhotoItem>): News = when {
            next == have -> News.SAME
            next.size > have.size && next.subList(0, have.size) == have -> News.MORE
            else -> News.NEW
        }

        fun join(have: List<PhotoItem>, page: List<PhotoItem>): List<PhotoItem> {
            val here = have.mapTo(HashSet()) { it.id }
            return have + page.filter { here.add(it.id) }
        }
    }
}

internal class V4PhotoShelf(
    private val context: Context,
    private val main: Handler,
    private val chosen: () -> Set<Uri>,
    private val first: Int,
    private val show: (Set<Uri>) -> Unit,
    private val failed: () -> Unit,
) {
    private val worker = Executors.newSingleThreadExecutor()
    private val work = V4ScreenWork()
    private val pages = V4PhotoPages()
    private var loading = false
    val photos: List<PhotoItem> get() = pages.photos

    fun refresh() = read(0, photos.size.coerceAtLeast(first))

    fun more() { if (pages.ready && !loading && !pages.ended) read(photos.size, MORE) }

    fun stop() {
        work.begin()
        loading = false
    }

    fun clear() {
        stop()
        pages.clear()
    }

    fun close() {
        stop()
        worker.shutdown()
    }

    private fun read(from: Int, count: Int) {
        val generation = work.begin()
        val picked = if (from == 0) chosen() else emptySet()
        loading = true
        work.track(worker.submit {
            if (!work.isCurrent(generation)) return@submit
            val page = runCatching { page(from, count) }.getOrNull()
            val gone = if (page == null) emptySet() else runCatching { missing(picked, page) }.getOrDefault(emptySet())
            main.post {
                if (!work.isCurrent(generation)) return@post
                loading = false
                if (pages.take(from, count, page)) show(gone) else if (!pages.ready) failed()
            }
        })
    }

    private fun page(from: Int, count: Int): List<PhotoItem> {
        val query = Bundle().apply {
            putInt(ContentResolver.QUERY_ARG_LIMIT, count)
            putInt(ContentResolver.QUERY_ARG_OFFSET, from)
            putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, NEWEST_FIRST)
        }
        val columns = arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DATE_TAKEN, MediaStore.Images.Media.DATE_ADDED,
            MediaStore.Images.Media.BUCKET_ID, MediaStore.Images.Media.DATE_MODIFIED)
        return checkNotNull(context.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, columns, query, null)).use { rows ->
            buildList {
                while (size < count && rows.moveToNext()) add(PhotoItem(rows.getLong(0), RecentPhotoTimeline.timestamp(rows.getLong(1), rows.getLong(2)), rows.getLong(3), rows.getLong(4)))
            }
        }
    }

    private fun missing(picked: Set<Uri>, shown: List<PhotoItem>): Set<Uri> {
        val here = shown.mapTo(HashSet()) { it.id }
        val asked = picked.mapNotNull { uri -> uri.lastPathSegment?.toLongOrNull()?.let { it to uri } }.filter { it.first !in here }
        val found = HashSet<Long>()
        asked.chunked(ASKED).forEach { part ->
            val marks = part.joinToString(",") { "?" }
            context.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, arrayOf(MediaStore.Images.Media._ID),
                "${MediaStore.Images.Media._ID} IN ($marks)", part.map { it.first.toString() }.toTypedArray(), null)?.use { rows ->
                while (rows.moveToNext()) found += rows.getLong(0)
            } ?: return emptySet()
        }
        return asked.filter { it.first !in found }.mapTo(HashSet()) { it.second }
    }

    companion object {
        const val FIRST = 40
        const val NEWEST_FIRST = "${MediaStore.Images.Media.DATE_ADDED} DESC, ${MediaStore.Images.Media._ID} DESC"
        const val MORE = 80
        private const val ASKED = 400
    }
}
