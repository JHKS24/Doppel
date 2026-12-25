package local.androidrelay.companion.product.v4

import android.database.ContentObserver
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Size
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.clipboard.ClipboardOneTimeOffer
import local.androidrelay.companion.product.*
import local.androidrelay.companion.product.send.PhotoItem
import local.androidrelay.companion.product.send.PictureLoader
import local.androidrelay.companion.product.send.SendProgress
import local.androidrelay.companion.product.send.SendWords
import local.androidrelay.companion.product.send.SentPhotos
import local.androidrelay.companion.sharing.ShareFileProblem
import local.androidrelay.companion.sharing.ShareFileProblems

internal class V4PhotoDock(private val host: V4Host, saved: Bundle?) {
    interface Target {
        val stage: ProductMacStage
        fun showStage()
        fun showPhotos()
        fun unfold(open: Float)
        fun drawLine()
    }

    enum class Mode(val showsActions: Boolean = true) { IDLE, CHOSEN(false), PREPARING, WAITING, CLIPBOARD }

    private val activity = host.activity
    private val settings = host.settings
    private val ui = host.ui
    private val theme = ui.theme
    private val handler = Handler(Looper.getMainLooper())
    private val kept = items(saved).associateBy(PhotoItem::uri)
    private val selected = LinkedHashSet(kept.keys)
    private val lost = HashSet<Uri>()
    private var seat = saved?.takeIf { it.containsKey(SEAT) }?.let { it.getLong(SEAT) to it.getFloat(OFF) }
    private var looking = saved?.takeIf { it.containsKey(LOOKING) }?.getLong(LOOKING)
    private val pictures = PictureLoader<PhotoItem>({ photo -> thumbnail(photo, theme.dp(CELL_DP) * SHARP, null) }) { photo, cancel -> thumbnail(photo, theme.dp(THUMB_DP), cancel) }
    private val shelf = V4PhotoShelf(activity, handler, { selected.toSet() }, V4PhotoShelf.FIRST + (saved?.getInt(PLACE) ?: 0).coerceIn(0, DEEP), ::showPhotos) { say(ShareFileProblems.message(ShareFileProblem.UNREADABLE)) }
    private var target: Target? = null
    private var pushable = false
    private var front = false
    private var area: Any? = null
    private var mode: Mode? = null
    private var tucked = false
    private val results = V4SendResults(activity, host::say, showsWaiting = { target != null }, keep = { done, summary ->
        val photos = done.photos
        val failed = summary.failed
        if (photos) selected.addAll(failed.filter { it.authority == MediaStore.AUTHORITY })
        strip.mark()
        photos && selected.containsAll(failed)
    }, changed = ::draw)
    private val batch: () -> Unit = { follow() }
    private val again = Runnable { follow() }
    private val reload = Runnable { readPhotos() }
    private val catchUp = Runnable { if (front) showPhotos(emptySet()) }
    private val sent: () -> Unit = { handler.post { strip.mark(); drawSend(); viewer.refresh() } }
    private val changed = object : ContentObserver(handler) {
        override fun onChange(self: Boolean) {
            handler.removeCallbacks(reload)
            handler.postDelayed(reload, 400L)
        }
    }

    private val stripArea = FrameLayout(activity)
    private val scene = ProductSendScene(activity, ui)
    private val desk = Desk()
    private val strip: V4PhotoStrip = V4PhotoStrip(activity, ui, desk, scene, pictures) { shelf.more() }.apply { enlarge = { viewer.show(it) } }
    private val viewer: V4PhotoViewer = V4PhotoViewer(activity, ui, desk, scene, pictures, strip)
    private val notice = ui.line("").apply {
        gravity = Gravity.CENTER_VERTICAL
        minHeight = theme.dp(CELL_DP)
        setPadding(theme.dp(INSIDE), 0, theme.dp(INSIDE), 0)
        visibility = View.GONE
    }
    private val head = ProductSendHead(activity, ui, UiText.text("보내기 취소"), ::cancel) { cancelClipboardOffer(); draw() }
    private val ways = ProductTileButtons(activity, theme, listOf(1, 1, 1)).apply {
        addView(ProductTileButton(activity, ui, "photo", UiText.text("사진")) { sendFrom("photos") }.apply { tag = V4ViewTags.SEND_PHOTOS })
        addView(ProductTileButton(activity, ui, "file", UiText.text("파일")) { sendFrom("files") })
        addView(ProductTileButton(activity, ui, "clip", UiText.text("클립보드")) { sendFrom("clipboard") })
    }
    private val sendButton = ProductTileButton(activity, ui, null, SendWords.choose(true, 1), main = true) { strip.launch(selected.toList()) }
    private val chosen = ProductTileButtons(activity, theme, listOf(1, 2)).apply {
        addView(ProductTileButton(activity, ui, null, UiText.text("취소")) { selected.clear(); strip.mark(); draw() }.apply { contentDescription = UiText.text("고른 것 풀기") })
        addView(sendButton)
        visibility = View.INVISIBLE
    }
    private val keys = FrameLayout(activity).apply {
        addView(ways, FrameLayout.LayoutParams(-1, -1))
        addView(chosen, FrameLayout.LayoutParams(-1, -1))
    }
    val panel: V4PhotoPanel = V4PhotoPanel(activity, theme, head, stripArea, strip, keys).apply {
        hidden = settings.prefs.getBoolean(HIDDEN, false)
        moved = ::moved
        asked = { target?.showPhotos() }
        kept = { on ->
            settings.prefs.edit().putBoolean(HIDDEN, on).apply()
            observePhotos()
        }
        woke = ::readPhotos
    }

    fun saved() = Bundle().apply {
        val items = selected.map(::item)
        putLongArray(IDS, items.map(PhotoItem::id).toLongArray())
        putLongArray(TIMES, items.map(PhotoItem::at).toLongArray())
        putLongArray(ALBUMS, items.map(PhotoItem::album).toLongArray())
        putLongArray(CHANGES, items.map(PhotoItem::modified).toLongArray())
        strip.seat()?.let { (place, off) ->
            putInt(PLACE, place)
            putLong(SEAT, strip.photos[place].id)
            putFloat(OFF, off)
        }
        looking?.let { putLong(LOOKING, it) }
    }

    private fun item(uri: Uri): PhotoItem = strip.placeOf(uri)?.let(strip.photos::getOrNull) ?: kept[uri] ?: PhotoItem(uri.lastPathSegment?.toLongOrNull() ?: 0, 0, 0)

    private fun moved(open: Float) {
        target?.unfold(open)
        if (tucked == open <= -.5f) return
        tucked = !tucked
        draw()
    }

    fun show(next: Target, push: Boolean) {
        target = next
        pushable = push
        panel.pinned = push
        next.unfold(panel.open)
        area = null
        mode = null
        follow()
    }

    fun hide(from: Target) {
        if (target !== from) return
        viewer.stop()
        strip.stop()
        panel.fold()
        target = null
        handler.removeCallbacks(again)
        observePhotos()
        shelf.stop()
    }

    fun back(): Boolean {
        if (viewer.back()) return true
        if (!panel.unfolded) return false
        panel.settle(0)
        return true
    }

    fun resume() {
        front = true
        SentPhotos.now.watch(sent)
        V4PhotoBatches.watch(batch)
        results.resume()
        observePhotos()
        readPhotos()
    }

    fun pause() {
        if (activity.isChangingConfigurations) looking = viewer.shown?.id ?: looking
        front = false
        observePhotos()
        SentPhotos.now.unwatch(sent)
        viewer.stop()
        strip.stop()
        panel.fold()
        handler.removeCallbacks(again)
        V4PhotoBatches.unwatch(batch)
        results.pause()
    }

    fun destroy() {
        pause()
        viewer.destroy()
        shelf.close()
        pictures.close()
    }

    fun refresh() = draw()

    fun sending(): String? = if (linked()) jobWords() else null

    private var going: SendProgress? = null

    private fun linked() = host.frame().state == ProductConnectionActions.State.CONNECTED

    private fun jobWords() = going?.let { SendWords.going(it.kinds, it.total - if (linked()) 0 else it.failed, it.received, linked()) }

    private fun follow() {
        handler.removeCallbacks(again)
        draw()
        if (front && target != null && going?.preparing == true) handler.postDelayed(again, TICK_MS)
    }

    private fun draw() {
        if (target == null) return
        drawStrip()
        val now = V4PhotoBatches.progress(host.primaryMac())
        going = now
        val once = ClipboardOneTimeOffer.state
        val next = when {
            selected.isNotEmpty() && !tucked -> Mode.CHOSEN
            now?.preparing == true -> Mode.PREPARING
            now != null -> Mode.WAITING
            ClipboardOneTimePresentation.pending(once) -> Mode.CLIPBOARD
            else -> Mode.IDLE
        }
        if (next != mode) {
            mode = next
            ways.visibility = if (next.showsActions) View.VISIBLE else View.INVISIBLE
            chosen.visibility = if (next.showsActions) View.INVISIBLE else View.VISIBLE
        }
        drawSend()
        when {
            now != null -> showJob(jobWords(), if (linked()) now.share else null, ClipboardOneTimePresentation.pending(once))
            ClipboardOneTimePresentation.pending(once) -> showJob(ClipboardOneTimePresentation.state(once).orEmpty(), null)
            else -> showJob(null, null)
        }
        target?.drawLine()
    }

    private fun drawSend() {
        if (selected.isEmpty()) return
        val again = selected.all { SentPhotos.now.state(item(it)) == SentPhotos.State.SENT }
        sendButton.show(if (again) SendWords.again(selected.size) else SendWords.choose(true, selected.size))
    }

    private fun showJob(line: String?, share: Float?, clipboardPending: Boolean = false) =
        head.show(line?.takeUnless { pushable && sending() != null } ?: UiText.text("Mac으로 보내기"), line, share?.coerceAtLeast(.03f),
            if (area == "photos" && host.primaryMac() != null && !settings.prefs.getBoolean(PUSHED, false)) UiText.text("꾹 눌러 끌어도 보내요") else "", clipboardPending)

    private fun put(view: android.widget.TextView, value: String) { if (view.text.toString() != value) view.text = value }

    private fun drawStrip() {
        val on = ProductHomeLayout.visible(activity, ProductHomeLayout.RECENT_PHOTOS)
        val next: Any = if (!on) "off" else if (!ProductPermissions.hasPhotoAccess(activity)) "access" else "photos"
        if (next == area) return
        area = next
        observePhotos()
        stripArea.removeAllViews()
        stripArea.visibility = if (next == "off") View.GONE else View.VISIBLE
        panel.usable = false
        when (next) {
            "photos" -> {
                strip.minimumHeight = theme.dp(CELL_DP)
                stripArea.addView(strip, FrameLayout.LayoutParams(-1, -1))
                stripArea.addView(notice, FrameLayout.LayoutParams(-1, -2))
                if (panel.hidden) say("") else readPhotos()
            }
            else -> {
                shelf.clear()
                strip.show(emptyList(), hold = false)
                selected.clear()
                if (next == "access") stripArea.addView(LinearLayout(activity).apply {
                    gravity = Gravity.CENTER_VERTICAL
                    minimumHeight = theme.dp(CELL_DP)
                    setPadding(theme.dp(INSIDE), 0, theme.dp(INSIDE), 0)
                    addView(ui.line(UiText.text("사진 접근을 허용하면 최근 사진이 여기에 보여요")), LinearLayout.LayoutParams(0, -2, 1f))
                    addView(ui.smallButton(UiText.text("허용")) { host.callbacks.requestAccess("photos") },
                        LinearLayout.LayoutParams(-2, -2).apply { marginStart = theme.dp(14) })
                }, FrameLayout.LayoutParams(-1, -2))
            }
        }
    }

    private fun say(line: String) {
        put(notice, line)
        notice.visibility = if (line.isEmpty()) View.GONE else View.VISIBLE
        strip.visibility = if (line.isEmpty()) View.VISIBLE else View.GONE
        panel.usable = line.isEmpty() && area == "photos"
    }

    private fun observePhotos() {
        handler.removeCallbacks(reload)
        activity.contentResolver.unregisterContentObserver(changed)
        if (front && target != null && area == "photos" && !panel.hidden)
            activity.contentResolver.registerContentObserver(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, true, changed)
    }

    private fun readPhotos() {
        if (!front || target == null || area != "photos" || panel.stowed) return
        if (viewer.open) {
            handler.removeCallbacks(reload)
            handler.postDelayed(reload, SETTLE_MS)
            return
        }
        shelf.refresh()
    }

    private fun showPhotos(gone: Set<Uri>) {
        if (activity.isDestroyed || area != "photos") return
        lost += gone
        handler.removeCallbacks(catchUp)
        val photos = shelf.photos
        val news = V4PhotoPages.news(strip.photos, photos)
        if (news == V4PhotoPages.News.NEW && (strip.holds || !panel.still || scene.open || viewer.open)) {
            handler.postDelayed(catchUp, SETTLE_MS)
            return
        }
        say(if (photos.isEmpty()) UiText.text("보낼 사진이 아직 없어요") else "")
        val left = selected.removeAll(lost)
        lost.clear()
        if (news != V4PhotoPages.News.SAME) strip.show(photos, hold = selected.isNotEmpty())
        sitDown()
        strip.mark()
        viewer.extend()
        if (left) draw() else drawSend()
    }

    private fun sitDown() {
        seat?.let { (photo, off) -> strip.sit(photo, off) }
        seat = null
        val photo = looking?.let { id -> strip.photos.firstOrNull { it.id == id } }
        looking = null
        if (photo != null) strip.post { if (front) viewer.show(photo) }
    }

    private fun thumbnail(photo: PhotoItem, size: Int, cancel: CancellationSignal?): Bitmap = activity.contentResolver.loadThumbnail(photo.uri, Size(size, size), cancel)

    fun sendFrom(feature: String) {
        if (blocked(feature)) return
        when (feature) {
            "photos" -> host.callbacks.pick(true)
            "files" -> host.callbacks.pick(false)
            else -> host.callbacks.sendClipboard()
        }
    }

    private fun blocked(feature: String): Boolean {
        if (settings.allows(feature)) return false
        if (!settings.enabled(feature)) {
            host.say(UiText.text(when (feature) {
                "photos" -> "사진 공유가 꺼져 있어요"
                "files" -> "파일 공유가 꺼져 있어요"
                else -> "클립보드 공유가 꺼져 있어요"
            }))
            host.go(V4Destinations.feature(feature))
            return true
        }
        val frame = host.frame()
        val action = frame.display.actions.first()
        host.say(frame.display.text, ProductConnectionActions.label(action)) { host.run(action) }
        return true
    }

    private fun send(uris: List<Uri>): Boolean {
        if (uris.isEmpty() || blocked("photos")) return false
        results.submitted += V4PhotoBatches.send(activity.applicationContext, uris) ?: return false
        selected.removeAll(uris.toSet())
        strip.mark()
        draw()
        return true
    }

    private fun cancel() {
        if (going != null) V4PhotoBatches.cancelAll(host.primaryMac()) else cancelClipboardOffer()
        draw()
    }

    private fun words(count: Int) = if (linked()) ProductSendScene.Words(UiText.text("여기로 끌어다 놓으면") + "\n" + UiText.text("Mac으로 보내요"),
        if (count == 1) UiText.text("놓으면 보내요") else UiText.format("놓으면 {0}장 보내요", count))
    else ProductSendScene.Words(UiText.text("여기로 끌어다 놓으면") + "\n" + UiText.text("연결될 때 보내요"),
        if (count == 1) UiText.text("놓으면 연결될 때 보내요") else UiText.format("놓으면 연결될 때 {0}장 보내요", count))

    private inner class Desk : V4PhotoDesk {
        override val chosen get() = selected
        override val stage get() = target?.stage
        override val panel get() = this@V4PhotoDock.panel
        override val pushable get() = this@V4PhotoDock.pushable
        override fun showStage() { target?.showStage() }
        override fun blocked() = blocked("photos")
        override fun send(uris: List<Uri>) = this@V4PhotoDock.send(uris)
        override fun pushed() { if (!settings.prefs.getBoolean(PUSHED, false)) settings.prefs.edit().putBoolean(PUSHED, true).apply() }
        override fun changed() { strip.mark(); draw() }
        override fun hushed(on: Boolean) = head.quiet(on)
        override fun words(count: Int) = this@V4PhotoDock.words(count)
    }

    private companion object {
        const val TICK_MS = 150L
        const val CELL_DP = ProductPhotoCell.STRIP_DP
        const val INSIDE = 12
        const val THUMB_DP = 128
        const val SHARP = 5
        const val SETTLE_MS = 400L
        const val DEEP = 4_000
        const val IDS = "ids"
        const val TIMES = "times"
        const val ALBUMS = "albums"
        const val CHANGES = "changes"
        const val PLACE = "place"
        const val SEAT = "seat"
        const val OFF = "off"
        const val LOOKING = "looking"

        fun items(saved: Bundle?): List<PhotoItem> {
            val ids = saved?.getLongArray(IDS) ?: return emptyList()
            val rest = listOf(TIMES, ALBUMS, CHANGES).map { saved.getLongArray(it) ?: LongArray(ids.size) }
            return ids.indices.map { PhotoItem(ids[it], rest[0][it], rest[1][it], rest[2][it]) }
        }
        const val PUSHED = "photoPushed"
        const val HIDDEN = "homePhotosHidden"
    }
}

internal fun cancelClipboardOffer() {
    if (!ClipboardOneTimePresentation.pending(ClipboardOneTimeOffer.state)) return
    ClipboardOneTimeOffer.clear()
    ProductSignals.clipboardImageChanged()
}
