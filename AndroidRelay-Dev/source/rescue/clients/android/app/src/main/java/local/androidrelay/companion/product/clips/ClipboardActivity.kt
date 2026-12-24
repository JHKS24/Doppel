package local.androidrelay.companion.product.clips

import android.app.Activity
import android.app.Dialog
import android.content.ClipboardManager
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.clipboard.BackgroundClipboard
import local.androidrelay.companion.clipboard.ReceivedClipboardProvider
import local.androidrelay.companion.clipboard.clipboardOfferOrder
import local.androidrelay.companion.maccontrol.ClipboardHistoryQuery
import local.androidrelay.companion.maccontrol.ClipboardHistoryQuery.Operation
import local.androidrelay.companion.maccontrol.ClipboardHistoryReading
import local.androidrelay.companion.maccontrol.ClipboardHistoryRow
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlUiState
import local.androidrelay.companion.product.ProductAccess
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductKeptFocus
import local.androidrelay.companion.product.ProductMark
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.ProductPlace
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductTabs
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductType
import local.androidrelay.companion.product.send.SendFlight
import local.androidrelay.companion.product.send.SendWords
import java.time.LocalDate
import java.util.concurrent.Executors

class ClipboardActivity : LocalizedActivity() {
    private val ui by lazy { ProductComponents(this) }
    private val theme get() = ui.theme
    private val settings by lazy { ProductSettings(this) }
    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val currentWorker = Executors.newSingleThreadExecutor()
    private val sender by lazy { ClipboardSender(this, ui, ::fly) { ui.toast(it) } }
    private lateinit var flight: SendFlight
    private var toMac: View? = null
    private var pasted: Bitmap? = null
    private val previews = ClipboardPreviews(worker, { handler.post(it) }, ::askPreview, THUMB)
    private val feed = ClipboardFeed({ cursor, reply -> ClipboardHistoryReading.list(cursor, reply, MacControlClient::clipboardHistory) }, ::later, ::draw)
    private lateinit var page: ProductPage
    private lateinit var card: LinearLayout
    private lateinit var tabs: ProductTabs
    private lateinit var list: LinearLayout
    private var mac = MacControlUiState(message = "")
    private var currentCard: ClipboardCard? = null
    private val present get() = currentCard?.content
    private var filter = ClipboardWords.Filter.ALL
    private var pictures: List<Pair<String, ImageView>> = emptyList()
    private val receiving = mutableSetOf<String>()
    private var copiedImage: Pair<String, String>? = null
    private val leaving = LinkedHashMap<String, ClipboardHistoryRow>()
    private var sheet: Dialog? = null
    private var drawn: Any? = null
    private val copied = ClipboardManager.OnPrimaryClipChangedListener {
        if (settings.enabled("clipboard") && !BackgroundClipboard.isActive) {
            getSystemService(ClipboardManager::class.java).primaryClipDescription?.timestamp
                ?.takeIf { it > 0 }?.let(clipboardOfferOrder::observe)
        }
        handler.post(::readPresent)
    }
    private val oneTime: () -> Unit = { handler.post { sender.observe() } }
    private val scrolled = ViewTreeObserver.OnScrollChangedListener { showPictures() }
    private val macChanged: (MacControlUiState) -> Unit = { next ->
        mac = next
        feed.open(next.connectionToken.takeIf { next.connected && next.clipboardHistorySupported && settings.allows("clipboard") })
        draw()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        filter = ClipboardWords.Filter.entries[savedInstanceState?.getInt(FILTER) ?: 0]
        flight = SendFlight(this, ui)
        lateinit var more: View
        more = ui.iconButton("more", UiText.text("더 보기")) { ui.menu(more, UiText.text("클립보드 설정 열기") to ::openSettings) }
        page = ui.page(UiText.text("클립보드"), listOf(more)) { finish() }
        card = ui.column()
        list = ui.column()
        page.body.addView(card, LinearLayout.LayoutParams(-1, -2))
        tabs = ui.tabs(listOf(UiText.text("전체"), UiText.text("고정", "list"), UiText.text("이미지", "list")), filter.ordinal) {
            filter = ClipboardWords.Filter.entries[it]
            draw()
        }
        page.bleed(tabs)
        list.setPadding(theme.dp(ProductTheme.GUTTER), 0, theme.dp(ProductTheme.GUTTER), 0)
        page.bleed(list)
        previews.next = ::showPictures
        ProductInsets.apply(this, page)
        setContentView(page)
        drawCard()
        draw()
    }

    override fun onSaveInstanceState(out: Bundle) {
        out.putInt(FILTER, filter.ordinal)
        super.onSaveInstanceState(out)
    }

    override fun onResume() {
        super.onResume()
        getSystemService(ClipboardManager::class.java).addPrimaryClipChangedListener(copied)
        ProductSignals.addListener(oneTime)
        page.scroll.viewTreeObserver.addOnScrollChangedListener(scrolled)
        MacControlClient.addListener(macChanged)
        sender.observe(announce = false)
        flight.ready()
        if (hasWindowFocus()) readPresent()
        list.post(::showPictures)
    }

    override fun onPause() {
        sheet?.dismiss()
        getSystemService(ClipboardManager::class.java).removePrimaryClipChangedListener(copied)
        ProductSignals.removeListener(oneTime)
        page.scroll.viewTreeObserver.removeOnScrollChangedListener(scrolled)
        MacControlClient.removeListener(macChanged)
        feed.close()
        previews.stop()
        flight.stop()
        super.onPause()
    }

    override fun onDestroy() {
        sheet?.dismiss()
        handler.removeCallbacksAndMessages(null)
        sender.close()
        worker.shutdown()
        currentWorker.shutdown()
        super.onDestroy()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) readPresent()
    }

    private fun openSettings() = ProductAccess.openFeatureSettings(this, "clipboard")

    private fun later(delay: Long, run: () -> Unit): () -> Unit {
        val task = Runnable(run)
        handler.postDelayed(task, delay)
        return { handler.removeCallbacks(task) }
    }

    private fun readPresent() {
        val next = ClipboardCard.read(settings.enabled("clipboard")) { PresentClip.read(this) }
        if (next == currentCard) return
        currentCard = next
        if (next.enabled && next.content == null && intent.getBooleanExtra(ASKED, false)) ui.toast(UiText.text("이미지나 텍스트를 복사한 뒤 다시 보내 주세요."))
        drawCard()
        draw()
    }

    private fun drawCard() {
        card.removeAllViews()
        toMac = null
        pasted = null
        if (!settings.enabled("clipboard")) {
            card.addView(ui.ask(UiText.text("클립보드 공유가 꺼져 있어요"), UiText.text("켜면 복사한 것을 Mac과 주고받아요."), UiText.text("클립보드 설정 열기"), ::openSettings), space(16))
            return
        }
        val now = present ?: return
        val tight = theme.roomForControls < 240
        val head = LinearLayout(this).apply {
            orientation = if (tight) LinearLayout.VERTICAL else LinearLayout.HORIZONTAL
            if (!tight) gravity = Gravity.CENTER_VERTICAL
            addView(ui.text(UiText.text("현재 클립보드"), ProductType.CAPTION, theme.secondary, strong = true),
                if (tight) LinearLayout.LayoutParams(-1, -2) else LinearLayout.LayoutParams(0, -2, 1f))
            if (now.at > 0) addView(ui.caption(ClipboardWords.copied(now.fromMac.not(), ClipboardWords.moment(this@ClipboardActivity, now.at))),
                LinearLayout.LayoutParams(-2, -2).apply { if (!tight) marginStart = theme.dp(12) })
        }
        val more = ui.outlinedIcon("more", UiText.text("더 보기")) { inHistory()?.let(::open) }.apply { tag = MORE }
        val buttons = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(ui.mainButton(UiText.text("Mac으로 보내기")) { sender.send(explicit = true) }.also { toMac = it }, LinearLayout.LayoutParams(0, -2, 1f))
            addView(more, LinearLayout.LayoutParams(more.layoutParams.width, more.layoutParams.height).apply { marginStart = theme.dp(8) })
        }
        val shown: View = when {
            now.sensitive -> ui.line(UiText.text("민감한 내용이라 여기에 보여 주지 않아요"))
            now.image != null -> picture(152).also { view ->
                view.contentDescription = UiText.text("이미지")
                currentWorker.execute {
                    val bitmap = runCatching { PresentClip.picture(applicationContext, now.image, LARGE) }.getOrNull()
                    handler.post {
                        if (bitmap == null || isDestroyed || now != present) return@post
                        pasted = bitmap
                        view.setImageBitmap(bitmap)
                    }
                }
            }
            else -> ui.text(now.text.orEmpty(), ProductType.NAME, strong = true).apply { shorten(this, 4) }
        }
        card.addView(ui.card(head, shown.apply { (layoutParams as? LinearLayout.LayoutParams ?: LinearLayout.LayoutParams(-1, -2)).let {
            it.topMargin = theme.dp(10)
            layoutParams = it
        } }, buttons.apply { layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(16) } }), space(16))
        showMore()
    }

    private fun fly() {
        val now = present ?: return
        val from = toMac ?: return
        flight.fly(from, listOf(if (now.image != null) pasted else flight.paper(now.text.orEmpty())), 1)
    }

    private fun space(bottom: Int) = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(bottom) }

    private fun picture(height: Int) = ImageView(this).apply {
        scaleType = ImageView.ScaleType.CENTER_CROP
        background = theme.rounded(theme.tile, 9)
        clipToOutline = true
        layoutParams = LinearLayout.LayoutParams(-1, theme.dp(height))
    }

    private fun shorten(view: TextView, lines: Int) {
        view.maxLines = lines
        view.ellipsize = TextUtils.TruncateAt.END
    }

    private fun inHistory() = present?.let { clip ->
        ClipboardWords.current(visible(), clip.text, feed.onPhone.takeIf { clip.fromMac }, copiedImage,
            clip.image?.takeIf { ReceivedClipboardProvider.isReceived(it) }?.lastPathSegment)
    }

    private fun visible() = feed.rows.filterNot { it.id in leaving }

    private fun showMore() {
        card.findViewWithTag<View>(MORE)?.visibility = if (inHistory() == null) View.GONE else View.VISIBLE
    }

    private fun draw() {
        if (!::list.isInitialized) return
        val rows = visible()
        val state = listOf(rows, filter, feed.state, feed.onPhone, currentCard, receiving.toSet(), mac.connected, mac.clipboardHistorySupported, LocalDate.now())
        if (state == drawn) return
        drawn = state
        previews.keep(feed.rows.mapTo(HashSet()) { it.id })
        ProductKeptFocus.redraw(list, ::fill)
    }

    private fun fill() {
        list.removeAllViews()
        pictures = emptyList()
        showMore()
        val listed = settings.enabled("clipboard") && mac.connected && mac.clipboardHistorySupported && feed.state != ClipboardFeed.State.OFF
        tabs.visibility = if (listed) View.VISIBLE else View.GONE
        if (!settings.enabled("clipboard")) return
        val words = when {
            !mac.connected -> "Mac과 연결되면 Mac의 클립보드 기록이 보여요"
            !mac.clipboardHistorySupported -> "Mac 앱을 업데이트하면 Mac의 클립보드 기록이 보여요"
            feed.state == ClipboardFeed.State.OFF -> "Mac에서 폰으로 클립보드 공유가 꺼져 있어요. Mac 앱의 클립보드 설정에서 켜 주세요."
            feed.state == ClipboardFeed.State.LOADING -> "불러오고 있어요"
            else -> null
        }
        if (words != null) {
            list.addView(ui.empty(UiText.text(words)))
            return
        }
        if (feed.failed) {
            val problem = if (feed.state == ClipboardFeed.State.NO_REPLY) "Mac이 응답하지 않아요" else "Mac의 클립보드 기록을 열지 못했어요"
            list.addView(ui.messageRow(UiText.text(problem), UiText.text("다시 시도")) { feed.refresh() }.apply { place(ProductPlace.LIST) })
        }
        val today = LocalDate.now()
        val groups = ClipboardWords.groups(visible(), filter, today, { SendWords.day(it, today, resources.configuration.locales[0]) })
        if (groups.isEmpty() && !feed.failed) list.addView(ui.empty(UiText.text("복사한 것이 아직 없어요")))
        val shown = ArrayList<Pair<String, ImageView>>()
        val current = inHistory()?.id
        groups.forEach { group ->
            list.addView(ui.sectionCaption(group.title).apply { setPadding(theme.dp(8), paddingTop, theme.dp(8), paddingBottom) })
            list.addView(ui.lines(*group.rows.map { line(it, shown, it.id == current) }.toTypedArray()))
        }
        pictures = shown
        list.post(::showPictures)
    }

    private fun line(row: ClipboardHistoryRow, shown: MutableList<Pair<String, ImageView>>, current: Boolean): View {
        val thumb = if (!row.image) null else ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = theme.rounded(theme.tile, 7)
            clipToOutline = true
            layoutParams = LinearLayout.LayoutParams(theme.dp(64), theme.dp(48))
            previews.picture(row.id)?.let(::setImageBitmap)
            shown += row.id to this
        }
        val more = ui.iconButton("more", UiText.text("더 보기"), theme.secondary) { open(row) }
        return ui.row(row.text?.trim()?.ifEmpty { row.text } ?: UiText.text("이미지"), "", trailing = more, leading = thumb, action = { toPhone(row) }).apply {
            minimumHeight = theme.dp(68)
            shorten(title, 2)
            (more.layoutParams as ViewGroup.MarginLayoutParams).marginEnd = -theme.dp(12)
            if (row.id in receiving) showDetail(UiText.text("받는 중"), theme.link)
            else if (current) showDetail(UiText.text("현재 클립보드"), theme.link)
            else showDetail(UiText.format("{0}, {1}", ClipboardWords.origin(row), ClipboardWords.listed(this@ClipboardActivity, row)))
        }
    }

    private fun showPictures() {
        if (feed.state == ClipboardFeed.State.CLOSED) return
        val area = Rect()
        previews.show(pictures.filter { (_, view) -> view.isAttachedToWindow && view.getGlobalVisibleRect(area) })
    }

    private fun askPreview(id: String, answer: (ByteArray?) -> Unit) = askImage(id, THUMB, answer)

    private fun askImage(id: String, pixels: Int, answer: (ByteArray?) -> Unit, active: () -> Boolean = { true }) =
        ClipboardHistoryReading.item(ClipboardHistoryQuery(Operation.IMAGE, id = id, pixels = pixels), { bytes, _ -> answer(bytes) }, active, MacControlClient::clipboardHistory)

    private fun act(row: ClipboardHistoryRow, operation: Operation, done: String, otherwise: String) {
        if (operation == Operation.TO_PHONE) {
            if (!receiving.add(row.id)) return
            draw()
        }
        val before = if (operation == Operation.TO_PHONE && row.image) ClipboardBridgeStore.revision(this) else null
        MacControlClient.clipboardHistory(ClipboardHistoryQuery(operation, id = row.id)) { reply ->
            if (isDestroyed) return@clipboardHistory
            if (before != null && reply?.ok == true) {
                ClipboardBridgeStore.lastReceivedImage(this, after = before)?.let { copiedImage = row.id to it }
            }
            if (operation == Operation.TO_PHONE && receiving.remove(row.id)) draw()
            ui.toast(if (reply?.ok == true) UiText.text(done) else ClipboardWords.failure(reply, otherwise, toMac = operation == Operation.TO_MAC))
            feed.refresh()
        }
    }

    private fun toPhone(row: ClipboardHistoryRow) = act(row, Operation.TO_PHONE, "폰에 복사했어요", "폰에 복사됐는지 확인하지 못했어요")

    private fun delete(row: ClipboardHistoryRow) {
        leaving[row.id] = row
        draw()
        ui.undoToast(UiText.text("삭제했어요"), gone = { remove(row.id) }) {
            leaving.remove(row.id)
            draw()
        }
    }

    private fun remove(id: String) {
        leaving[id] ?: return
        MacControlClient.clipboardHistory(ClipboardHistoryQuery(Operation.DELETE, id = id)) { reply ->
            leaving.remove(id)
            if (isDestroyed) return@clipboardHistory
            if (reply?.ok != true) ui.toast(ClipboardWords.failure(reply, "삭제하지 못했어요"))
            feed.refresh()
            draw()
        }
    }

    private fun open(row: ClipboardHistoryRow) {
        lateinit var shown: Dialog
        fun choice(name: String, danger: Boolean = false, run: () -> Unit) = ui.row(UiText.text(name), mark = ProductMark.NONE, danger = danger, action = {
            shown.dismiss()
            run()
        })
        val content = ui.column().apply {
            addView(if (row.image) large(row) else quote(row), LinearLayout.LayoutParams(-1, if (row.image) theme.dp(192) else -2))
            addView(ui.sheetRows(
                choice("폰에 복사") { toPhone(row) },
                choice("Mac으로 보내기") { act(row, Operation.TO_MAC, "Mac에 복사했어요", "Mac에 복사하지 못했어요") },
                if (row.pinned) choice("고정 해제") { act(row, Operation.UNPIN, "고정을 해제했어요", "고정을 해제하지 못했어요") }
                else choice("고정") { act(row, Operation.PIN, "고정했어요", "고정하지 못했어요") },
                choice("삭제", danger = true) { delete(row) },
            ).apply { (layoutParams as LinearLayout.LayoutParams).topMargin = theme.dp(14) })
        }
        shown = ui.sheet(UiText.text(if (row.image) "이미지" else "복사한 글"),
            ClipboardWords.copied(row.fromPhone, ClipboardWords.moment(this, row.at)), content, listOf(ProductDialogAction(UiText.text("닫기"))),
            onDismiss = { sheet = null })
        sheet = shown
    }

    private fun quote(row: ClipboardHistoryRow): View {
        val words = ui.body(row.text.orEmpty()).apply { shorten(this, QUOTE_LINES) }
        val all = ui.link(UiText.text("모두 보기")) {}.apply { visibility = View.GONE }
        fun fits() = words.layout?.let { it.lineCount <= QUOTE_LINES && it.getEllipsisCount(it.lineCount - 1) == 0 } != false
        fun follow() = words.post { all.visibility = if (words.maxLines != QUOTE_LINES || fits()) View.GONE else View.VISIBLE }
        all.setOnClickListener {
            words.maxLines = Int.MAX_VALUE
            words.ellipsize = null
            all.visibility = View.GONE
        }
        if (row.text.orEmpty().toByteArray().size == row.size) {
            ui.selectable(words)
            follow()
        } else {
            all.visibility = View.VISIBLE
            all.isEnabled = false
            all.text = UiText.text("불러오고 있어요")
            ClipboardHistoryReading.item(ClipboardHistoryQuery(Operation.TEXT, id = row.id), { bytes, _ ->
                if (bytes == null) all.text = UiText.text("나머지 글을 불러오지 못했어요")
                else {
                    words.text = bytes.toString(Charsets.UTF_8)
                    ui.selectable(words)
                    all.isEnabled = true
                    all.text = UiText.text("모두 보기")
                    follow()
                }
            }, { words.isAttachedToWindow }, MacControlClient::clipboardHistory)
        }
        return ui.box(words, all)
    }

    private fun large(row: ClipboardHistoryRow) = picture(192).apply {
        scaleType = ImageView.ScaleType.FIT_CENTER
        previews.picture(row.id)?.let(::setImageBitmap)
        askImage(row.id, LARGE, { bytes ->
            if (bytes != null && !isDestroyed) worker.execute {
                if (!isAttachedToWindow) return@execute
                val bitmap = runCatching { PresentClip.picture(bytes, LARGE) }.getOrNull()
                handler.post { if (bitmap != null && isAttachedToWindow) {
                    setImageBitmap(bitmap)
                    previews.remember(row.id, bitmap)
                } }
            }
        }, { isAttachedToWindow })
    }

    companion object {
        private const val FILTER = "filter"
        private const val MORE = "more"
        private const val ASKED = "asked"
        private const val THUMB = 256
        private const val LARGE = 1_024
        private const val QUOTE_LINES = 8

        fun intent(activity: Activity, asked: Boolean) = Intent(activity, ClipboardActivity::class.java).putExtra(ASKED, asked)
    }
}
