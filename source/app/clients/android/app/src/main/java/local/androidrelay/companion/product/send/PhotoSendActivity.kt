package local.androidrelay.companion.product.send

import android.app.Activity
import android.content.Intent
import android.database.ContentObserver
import android.net.Uri
import android.os.Bundle
import android.os.CancellationSignal
import android.provider.MediaStore
import android.util.Size
import android.view.View
import android.widget.FrameLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductAccess
import local.androidrelay.companion.product.ProductChoice
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.ProductPermissions
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.Executors

class PhotoSendActivity : SendActivity() {
    override val photos = true
    private val reader = Executors.newSingleThreadExecutor()
    private val pictures = PictureLoader<PhotoItem> { photo, cancel ->
        contentResolver.loadThumbnail(photo.uri, Size(THUMB, THUMB), cancel)
    }
    private lateinit var order: PickOrder<PhotoItem>
    private lateinit var adapter: PhotoLineAdapter
    private lateinit var list: PhotoList
    private lateinit var header: FrameLayout
    private var wanted = longArrayOf()
    private var restoring: PhotoPosition? = null
    private var library: PhotoLibrary? = null
    private var shown: List<PhotoItem> = emptyList()
    private var album: Long? = null
    private var columns = 0
    private var reading: CancellationSignal? = null
    private val changed = object : ContentObserver(handler) {
        override fun onChange(self: Boolean) {
            handler.removeCallbacks(again)
            handler.postDelayed(again, SETTLE_MS)
        }
    }
    private val again = Runnable { load() }
    private val sent: () -> Unit = { handler.post { adapter.notifyDataSetChanged() } }

    override fun onCreate(savedInstanceState: Bundle?) {
        order = PickOrder()
        wanted = savedInstanceState?.getLongArray(CHOSEN) ?: longArrayOf()
        restoring = PhotoPosition.read(savedInstanceState)
        album = savedInstanceState?.takeIf { it.containsKey(ALBUM) }?.getLong(ALBUM)
        super.onCreate(savedInstanceState)
    }

    override fun build(page: ProductPage) {
        header = FrameLayout(this)
        list = PhotoList(this).apply {
            addHeaderView(header, null, false)
            reached = { if (order.extend(it, shown)) mark() }
            addOnLayoutChangeListener { _, left, _, right, _, _, _, _, _ -> if (right > left) fit(right - left) }
        }
        adapter = PhotoLineAdapter(ui, pictures, order, { SendWords.day(it.day, LocalDate.now(), resources.configuration.locales[0]) },
            { order.toggle(it); mark() }) {
            order.press(it, shown)
            list.beginRange()
            mark()
        }
        list.adapter = adapter
        page.list(list)
    }

    override fun onSaveInstanceState(out: Bundle) {
        out.putLongArray(CHOSEN, selectedIds())
        (restoring ?: adapter.position(list))?.save(out)
        album?.let { out.putLong(ALBUM, it) }
        super.onSaveInstanceState(out)
    }

    override fun onResume() {
        super.onResume()
        SentPhotos.now.watch(sent)
        contentResolver.registerContentObserver(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, changed)
    }

    override fun onPause() {
        SentPhotos.now.unwatch(sent)
        contentResolver.unregisterContentObserver(changed)
        handler.removeCallbacks(again)
        reading?.cancel()
        super.onPause()
    }

    override fun onDestroy() {
        reading?.cancel()
        reader.shutdownNow()
        pictures.close()
        super.onDestroy()
    }

    private fun selectedIds() = if (library == null) wanted else order.all.photoIds()

    override val chosenCount get() = if (library == null) wanted.size else order.size
    override fun chosen() = if (library == null) wanted.map { PhotoItem.uri(it) } else order.all.map { it.uri }

    override fun cards(uris: List<Uri>) = uris.map { uri -> order.all.firstOrNull { it.uri == uri }?.let(pictures::kept) }

    override fun clear() {
        wanted = longArrayOf()
        order.clear()
        adapter.mark(list)
    }

    override fun keep(items: List<Uri>) = select(items.mapNotNull { PhotoItem.selectionId(it.toString()) }.toLongArray())

    override fun restore(items: List<Uri>) {
        val current = library ?: return super.restore(items)
        order.restore(current.ordered(items.mapNotNull { PhotoItem.selectionId(it.toString()) }))
        adapter.mark(list)
    }

    private fun select(ids: LongArray) {
        val current = library
        if (current == null) wanted = ids else {
            val selected = current.ordered(ids.asList())
            if (order.all != selected) order.replace(selected)
            wanted = longArrayOf()
            adapter.mark(list)
        }
    }

    override fun load() {
        reading?.cancel()
        if (!ProductPermissions.hasPhotoAccess(this)) {
            library = null
            show()
            return
        }
        val cancel = CancellationSignal()
        reading = cancel
        if (library == null) head(ui.empty(UiText.text("사진을 불러오고 있어요")))
        reader.execute {
            val read = runCatching { PhotoLibrary.read(applicationContext, cancel) }
            handler.post {
                if (cancel.isCanceled || isDestroyed) return@post
                reading = null
                read.onSuccess(::take).onFailure { head(ui.panel(ui.messageRow(UiText.text("사진을 불러오지 못했어요"), UiText.text("다시 시도")) { load() })) }
            }
        }
    }

    private fun take(next: PhotoLibrary) {
        val selection = selectedIds()
        library = next
        select(selection)
        if (album != null && next.albums.none { it.id == album }) {
            order.endRange()
            album = null
        }
        show()
        showFoot()
    }

    private fun show() {
        val now = library
        page.title = now?.albums?.firstOrNull { it.id == album }?.name ?: UiText.text("사진 보내기")
        shown = now?.of(album).orEmpty()
        lay()
        head(when {
            now == null -> ui.ask(UiText.text("사진 접근을 허용해 주세요"), UiText.text("허용하면 폰의 사진을 여기서 고를 수 있어요."), UiText.text("허용")) {
                ProductAccess.request(this, "photos", settings::enabled, permissions::begin, {}) { ProductAccess.openFeatureSettings(this, it) }
            }
            ProductPermissions.hasPartialPhotoAccess(this) -> ui.panel(ui.messageRow(UiText.text("허용한 사진만 보여요"), UiText.text("사진 더 고르기")) {
                ProductPermissions.askMorePhotos(this)
            })
            shown.isEmpty() -> ui.empty(UiText.text("사진이 아직 없어요"))
            else -> null
        })
    }

    private fun head(view: View?) {
        header.removeAllViews()
        val side = theme.dp(theme.gutter)
        header.setPadding(side, 0, side, if (view == null) 0 else theme.dp(16))
        if (view != null) header.addView(view)
    }

    private fun fit(width: Int) {
        val next = maxOf(3, (width / resources.displayMetrics.density / CELL).toInt())
        if (next == columns) return
        columns = next
        list.post(::lay)
    }

    private fun lay() {
        val across = columns.coerceAtLeast(3)
        val saved = restoring?.takeIf { library != null && columns > 0 }
        adapter.show(list, shown, PhotoLine.lay(shown, across, ZoneId.systemDefault()), across, saved)
        if (saved != null) restoring = null
    }

    private fun mark() {
        adapter.mark(list)
        showFoot()
    }

    override fun menu(anchor: View) {
        val elsewhere = UiText.text("다른 곳에서 고르기") to { pickElsewhere() }
        if (library?.albums.isNullOrEmpty()) ui.menu(anchor, elsewhere, settingsChoice())
        else ui.menu(anchor, UiText.text("앨범 고르기") to ::chooseAlbum, elsewhere, settingsChoice())
    }

    private fun chooseAlbum() {
        val now = library ?: return
        val options = listOf(ProductChoice(UiText.text("모든 사진"), UiText.format("{0}장", now.photos.size))) +
            now.albums.map { ProductChoice(it.name, UiText.format("{0}장", it.count)) }
        ui.choices(UiText.text("앨범"), options, now.albums.indexOfFirst { it.id == album } + 1) { at ->
            val next = if (at == 0) null else now.albums[at - 1].id
            if (album != next) order.endRange()
            album = next
            show()
            list.setSelection(0)
        }
    }

    companion object {
        private const val CHOSEN = "chosenIds"
        private const val ALBUM = "album"
        private const val THUMB = 384
        private const val CELL = 150
        private const val SETTLE_MS = 400L

        fun intent(activity: Activity) = Intent(activity, PhotoSendActivity::class.java)
    }
}
