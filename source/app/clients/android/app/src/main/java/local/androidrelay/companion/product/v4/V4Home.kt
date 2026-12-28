package local.androidrelay.companion.product.v4

import android.app.Dialog
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacControlAction
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlUiState
import local.androidrelay.companion.product.*

internal class V4Home(private val host: V4Host, private val dock: V4PhotoDock, private val lock: V4LockRequest, private val find: V4LockRequest) : V4PhotoDock.Target {
    private val activity = host.activity
    private val ui = host.ui
    private val theme = ui.theme
    private val handler = Handler(Looper.getMainLooper())
    private val pinned = activity.resources.configuration.run { screenHeightDp / fontScale.coerceAtLeast(1f) >= PINNED_DP }
    private var frame = host.frame()
    private var face = host.face()
    override val stage = ProductMacStage(activity, ui)
    private val name = ui.text("", ProductType.NAME, strong = true).apply {
        maxLines = 2
        ellipsize = TextUtils.TruncateAt.END
    }
    private val opener = LinearLayout(activity).apply {
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        isFocusable = true
        background = theme.ripple(Color.TRANSPARENT, 12)
        setPadding(theme.dp(12), 0, theme.dp(8), 0)
        setOnClickListener { host.go(V4Destinations.CONNECTION) }
        addView(name, LinearLayout.LayoutParams(-2, -2, 1f))
        addView(ProductGlyphView(activity, "down", theme.label), LinearLayout.LayoutParams(theme.dp(20), theme.dp(20)).apply { marginStart = theme.dp(4) })
    }
    private val status = ui.caption("").apply {
        gravity = Gravity.CENTER
        minHeight = theme.dp(20)
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val buttons = V4MacButton.shown { ProductHomeLayout.visible(activity, it) }
    private val tiles = buttons.associateWith { button -> ui.tile(button.glyph) { press(button) }.apply { setOnLongClickListener { edit() } } }
    private val more = if (V4MacButton.more(buttons)) ui.tile("more") { showAll() }.apply { setOnLongClickListener { edit() } } else null
    private val brightness = ui.slider("sun", UiText.text("밝기")).apply {
        onStart = { MacControlClient.beginSliderInteraction(MacControlAction.SET_BRIGHTNESS) }
        onChange = { value, finished -> stage.light(value, smooth = false); MacControlClient.setBrightness(value, finished) }
    }
    private val volume = ui.slider("speaker", UiText.text("소리")).apply {
        onStart = { MacControlClient.beginSliderInteraction(MacControlAction.SET_VOLUME) }
        onChange = { value, finished -> MacControlClient.setVolume(value, finished) }
        onSymbol(UiText.text("출력 장치")) { chooseOutput() }
    }
    private val output = MacOutputPicker(activity, ui)
    private val alerts = V4AlertRow(host)
    private val rows = V4HomeRow.entries.filter { ProductHomeLayout.visible(activity, it.id) }
    private val today = if (V4HomeRow.TODAY in rows) V4TodayRow(host) else null
    private val playing = if (V4HomeRow.PLAYING in rows) V4PlayingRow(host) { face } else null
    private val debugging = if (V4HomeRow.DEBUGGING in rows) V4DebuggingRow(host) else null
    private var mac = MacControlUiState()
    private var kind = MacKind.LAPTOP
    private var lockedUntil = 0L
    private var said: String? = null
    private var shown: Pair<String, String?>? = null
    private var all: Dialog? = null
    private var covered = emptyList<View>()
    private var front = false
    private var stopToday: (() -> Unit)? = null
    private var stopWallpaper: (() -> Unit)? = null
    private var dressed = false
    private val unsay = Runnable { said = null; drawLine() }
    private val unlock = Runnable { drawStage() }
    private val observer: (MacControlUiState) -> Unit = { state ->
        mac = state
        drawControls()
        playing?.observe(state)
        output.observe(state)
        lock.observe(state)?.let(::lockAnswered)
        state.adjustmentFailure?.let { if (playing?.say(it) != true) host.say(it) }
    }

    val scroll = ProductPageScroll(activity)
    val view: View = ui.column().apply { clipChildren = true }

    init {
        val body = ProductPageBody(activity, theme.dp(ProductTheme.PAGE_WIDTH))
        body.addView(LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = theme.dp(56)
            setPadding(theme.dp(12), 0, theme.dp(12), 0)
            addView(FrameLayout(activity).apply { addView(opener, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER_VERTICAL)) }, LinearLayout.LayoutParams(0, -2, 1f))
            addView(ui.iconButton("helper", UiText.text("Dopp에게 묻기")) { host.askHelper() })
            addView(ui.iconButton("settings", UiText.text("설정")) { host.go(V4Tab.SETTINGS.id) })
        })
        body.addView(stage)
        body.addView(status, LinearLayout.LayoutParams(-1, -2).apply { marginStart = theme.dp(24); marginEnd = theme.dp(24); topMargin = -theme.dp(6) })
        val controls = ui.group(ProductTileGrid(activity).apply {
            tag = V4ViewTags.MAC_BUTTONS
            tiles.values.forEach { addView(it) }
            more?.let { addView(it) }
        }).apply {
            setPadding(theme.dp(12), theme.dp(2), theme.dp(12), 0)
            listOf(brightness, volume).forEach { addView(it, LinearLayout.LayoutParams(-1, -2)) }
        }
        val listed = ui.homeRows(*(listOfNotNull(alerts.view, today?.view, playing?.view) + debugging?.views.orEmpty()).toTypedArray(), edge = true)
        covered = listOf(controls, listed)
        body.addView(controls, LinearLayout.LayoutParams(-1, -2).apply { marginStart = theme.dp(12); marginEnd = theme.dp(12); topMargin = theme.dp(8) })
        body.addView(listed, LinearLayout.LayoutParams(-1, -2))
        body.clipChildren = false
        val page = ui.column().apply {
            clipChildren = false
            addView(body, LinearLayout.LayoutParams(-1, -2).apply { gravity = Gravity.CENTER_HORIZONTAL })
        }
        scroll.addView(page, FrameLayout.LayoutParams(-1, -2))
        (dock.panel.parent as? android.view.ViewGroup)?.removeView(dock.panel)
        dock.panel.above = if (pinned) 0 else theme.dp(8)
        (view as LinearLayout).addView(scroll, LinearLayout.LayoutParams(-1, 0, 1f))
        (if (pinned) view else page).addView(dock.panel, LinearLayout.LayoutParams(-1, -2))
        view.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> dock.panel.room = room(controls, page) }
        dock.show(this, pinned)
        more?.show(UiText.text("더 보기"), usable = true, on = false, words = UiText.text("더 보기"))
        draw()
    }

    fun front(on: Boolean) {
        if (front == on) return
        front = on
        playing?.front(on)
        stage.front(on)
        if (on) {
            stopToday = DoppReminders.observe { today?.refresh() }
            stopWallpaper = MacWallpaper.observe(activity, ::showWallpaper)
            MacControlClient.addListener(observer)
            MacControlClient.requestState()
            output.resume()
            refresh()
        } else {
            stopWallpaper?.invoke()
            stopWallpaper = null
            stopToday?.invoke()
            stopToday = null
            MacControlClient.flushSliders()
            MacControlClient.removeListener(observer)
        }
    }

    val player: String? get() = playing?.screen

    fun openPlayer(chosen: String) { playing?.reopen(chosen) }

    fun leave() {
        front(false)
        playing?.leave()
        output.dismiss()
        all?.dismiss()
        dock.hide(this)
        handler.removeCallbacksAndMessages(null)
    }

    fun refresh() {
        frame = host.frame()
        face = host.face()
        draw()
        alerts.refresh()
        today?.refresh()
        playing?.refresh()
        debugging?.refresh()
        dock.refresh()
    }

    fun say(message: String): Boolean {
        val width = status.width - status.paddingLeft - status.paddingRight
        if (!front || !status.isLaidOut || scroll.scrollY > stage.top || status.paint.measureText(message) > width) return false
        said = message
        handler.removeCallbacks(unsay)
        val time = activity.getSystemService(AccessibilityManager::class.java).getRecommendedTimeoutMillis(SAID_MS, AccessibilityManager.FLAG_CONTENT_TEXT)
        handler.postDelayed(unsay, time.toLong())
        drawLine()
        return true
    }

    private fun draw() {
        if (name.text.toString() != face.name) {
            name.text = face.name
            opener.contentDescription = UiText.format("{0}, 연결", face.name)
        }
        val pairing = host.primaryMac()
        val battery = ProductRuntime.macBattery.takeIf { face.usable }
        kind = MacKind.of(battery, pairing?.let { ProductHomeLayout.macKind(activity, it) }, face.name)
        if (battery != null && pairing != null) ProductHomeLayout.keepMacKind(activity, pairing, kind)
        stage.show(kind)
        stage.power(battery)
        drawLine()
        drawStage()
        drawControls()
    }

    private fun showWallpaper(next: Bitmap?) {
        if (next == null || stage.paper?.sameAs(next) != true) stage.wear(next, smooth = dressed)
        dressed = true
    }

    override fun drawLine() {
        val found = V4MacFind.line(mac, shut())
        val sending = if (said == null && found == null) dock.sending() else null
        val words = said ?: found ?: sending ?: face.line
        status.accessibilityLiveRegion = if (sending == null && V4MacFind.of(mac) != V4MacFind.CALLING) View.ACCESSIBILITY_LIVE_REGION_POLITE else View.ACCESSIBILITY_LIVE_REGION_NONE
        val charge = face.charge?.takeIf { words == face.line }
        if (shown == words to charge) return
        shown = words to charge
        status.text = if (charge == null) words else ui.charging(words, charge)
        status.contentDescription = if (charge == null) null else face.spoken
    }

    private fun shut() = kind == MacKind.LAPTOP && V4MacFind.shut(host.primaryMac(), mac.findLid)

    private fun drawStage() {
        val finding = V4MacFind.of(mac)
        stage.lid(shut())
        stage.ring(if (finding == V4MacFind.RINGING) MacControlClient::stopFindingMac else null)
        if (finding == V4MacFind.WAITING) stage.sleep(V4MacFind.title(mac)) { MacControlClient.stopFindingMac() }
        else when (face.screen) {
            V4HomeFace.Screen.AWAKE -> stage.awake()
            V4HomeFace.Screen.CONNECTING -> stage.sleep(face.line)
            V4HomeFace.Screen.ASLEEP -> {
                val action = face.action
                if (action == null) stage.sleep(UiText.text("Mac 연결하기")) { host.addMac() }
                else if (face.choose) stage.sleep(UiText.text("Mac 고르기")) { host.go(V4Destinations.CONNECTION) }
                else stage.sleep(ProductConnectionActions.label(action)) { host.run(action) }
            }
        }
        val session = face.usable && mac.connected
        stage.light(mac.brightness.takeIf { session })
        stage.lock(session && SystemClock.uptimeMillis() < lockedUntil)
    }

    private fun lockAnswered(message: String) {
        if (message != MacLockPresentation.locked()) { host.say(message); return }
        lockedUntil = SystemClock.uptimeMillis() + LOCKED_MS
        handler.removeCallbacks(unlock)
        handler.postDelayed(unlock, LOCKED_MS)
        drawStage()
        if (scroll.scrollY > stage.top) host.say(message) else view.announceForAccessibility(message)
    }

    private fun drawControls() {
        val session = face.usable && mac.connected && mac.supported
        tiles.forEach { (button, tile) ->
            val title = title(button)
            val usable = usable(button)
            tile.show(title, usable, on(button), listOfNotNull(title, if (usable) null else reason(button)).joinToString(", "))
        }
        val why = when {
            !face.usable -> face.blocked()
            !mac.connected -> UiText.text("Mac 연결 필요")
            !mac.supported -> UiText.text("지원 안 됨")
            else -> null
        }
        brightness.show(mac.brightness, session && mac.brightness != null, why, mac.brightnessError?.takeIf { session }?.let(MacControlErrorWords::short))
        volume.show(mac.volume, session && mac.volume != null, why, mac.volumeError?.takeIf { session }?.let(MacControlErrorWords::short))
        drawStage()
        drawLine()
    }

    private fun held() = frame.state == ProductConnectionActions.State.PAUSED

    private fun off() = frame.state == ProductConnectionActions.State.OFF

    private fun title(button: V4MacButton): String = when {
        button == V4MacButton.FIND -> V4MacFind.title(mac)
        button == V4MacButton.PAUSE && held() -> ProductConnectionActions.label(ProductConnectionActions.Action.RESUME)
        button == V4MacButton.OFF && off() -> ProductConnectionActions.label(ProductConnectionActions.Action.TURN_ON)
        else -> UiText.text(button.title)
    }

    private fun on(button: V4MacButton): Boolean = when (button) {
        V4MacButton.FIND -> V4MacFind.of(mac) != V4MacFind.NONE
        V4MacButton.MUTE -> face.usable && mac.muted == true
        else -> false
    }

    private fun usable(button: V4MacButton): Boolean = when (button) {
        V4MacButton.TRACKPAD, V4MacButton.SCREEN -> face.usable
        V4MacButton.LOCK -> (face.usable || reconnects()) && (MacLockPresentation.ready(mac) || MacControlAction.LOCK in mac.busy)
        V4MacButton.FIND -> MacFindPresentation.ready(mac)
        V4MacButton.MUTE -> face.usable && mac.connected && mac.supported && mac.muted != null
        V4MacButton.PAUSE -> frame.display.actions.any { it == ProductConnectionActions.Action.PAUSE || it == ProductConnectionActions.Action.RESUME }
        V4MacButton.OFF -> true
    }

    private fun reason(button: V4MacButton): String = when {
        button == V4MacButton.PAUSE -> face.line
        button == V4MacButton.FIND -> MacFindPresentation.subtitle(mac)
        !face.usable -> face.blocked()
        button == V4MacButton.LOCK -> MacLockPresentation.subtitle(mac)
        button == V4MacButton.MUTE -> mac.volumeError?.let(MacControlErrorWords::short)
            ?: UiText.text(if (mac.supported && mac.volume == null) "확인 중" else "지원 안 됨")
        else -> face.blocked()
    }

    private fun press(button: V4MacButton, finding: Boolean = V4MacFind.of(mac) != V4MacFind.NONE, state: ProductConnectionActions.State = frame.state) {
        if (!usable(button)) { host.say(reason(button)); return }
        when (button) {
            V4MacButton.TRACKPAD -> activity.startActivity(ProductTrackpadActivity.intent(activity))
            V4MacButton.LOCK -> lockMac()
            V4MacButton.FIND -> if (finding) MacControlClient.stopFindingMac() else find.tap(mac) { MacControlClient.findMac() }?.let { host.say(it) }
            V4MacButton.MUTE -> mac.muted?.let { MacControlClient.setMuted(!it) }
            V4MacButton.SCREEN -> activity.startActivity(android.content.Intent(activity, ReverseScreenViewerActivity::class.java))
            V4MacButton.PAUSE -> host.run(if (state == ProductConnectionActions.State.PAUSED) ProductConnectionActions.Action.RESUME else ProductConnectionActions.Action.PAUSE)
            V4MacButton.OFF -> host.run(if (state == ProductConnectionActions.State.OFF) ProductConnectionActions.Action.TURN_ON else ProductConnectionActions.Action.TURN_OFF)
        }
    }

    private fun reconnects() = frame.state == ProductConnectionActions.State.WAITING && !face.choose && host.primaryMac() != null

    private fun lockMac() {
        val refused = lock.tap(mac) {
            MacControlClient.lock(host.primaryMac())
            if (reconnects()) host.run(ProductConnectionActions.Action.CONNECT)
        }
        (refused ?: MacLockPresentation.waiting(mac))?.let { host.say(it) }
    }

    private fun showAll() {
        lateinit var sheet: Dialog
        val rows = ui.sheetRows()
        val finding = V4MacFind.of(mac) != V4MacFind.NONE
        val state = frame.state
        V4MacButton.available.filter { it !in tiles }.forEach { button ->
            val row = ui.row(title(button), if (usable(button)) "" else reason(button), mark = ProductMark.NONE, action = { sheet.dismiss(); press(button, finding, state) })
            rows.addView(ui.enabled(row, usable(button)))
        }
        rows.addView(ui.row(UiText.text("출력 장치"), value = MacOutputPicker.chosen(mac), action = { sheet.dismiss(); chooseOutput() }))
        sheet = ui.sheet(face.name, content = rows, onDismiss = { all = null })
        all = sheet
    }

    private fun chooseOutput() {
        if (!face.usable) host.say(face.blocked()) else output.show()?.let { host.say(it) }
    }

    private fun edit(): Boolean {
        host.go(V4Destinations.HOME_EDIT)
        return true
    }

    private fun room(from: View, page: View): Int {
        val top = (from.parent as View).top + from.top
        return if (pinned) view.height - top - theme.dp(6) else minOf(page.height + dock.panel.spared - top, scroll.height) - theme.dp(12)
    }

    override fun showStage() { if (scroll.scrollY > 0) scroll.smoothScrollTo(0, 0) }

    override fun showPhotos() = scroll.smoothScrollTo(0, if (pinned) 0 else scroll.getChildAt(0).height)

    override fun unfold(open: Float) = covered.forEach {
        it.alpha = 1f - open.coerceAtLeast(0f)
        it.visibility = if (open == 1f) View.INVISIBLE else View.VISIBLE
        it.translationY = if (pinned) -open.coerceAtMost(0f) * theme.dp(SLIP_DP) else 0f
    }

    private companion object {
        const val PINNED_DP = 540
        const val SLIP_DP = 24
        const val SAID_MS = 3_500
        const val LOCKED_MS = 4_000L
    }
}
