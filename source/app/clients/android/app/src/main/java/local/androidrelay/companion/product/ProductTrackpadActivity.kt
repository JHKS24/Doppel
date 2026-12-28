package local.androidrelay.companion.product

import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.permissions.MacPermissionRequests
import local.androidrelay.companion.permissions.PermissionCategory
import local.androidrelay.companion.permissions.PermissionRequestRecord
import local.androidrelay.companion.maccontrol.MacControlAction
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlUiState

class ProductTrackpadActivity : local.androidrelay.companion.LocalizedActivity() {
    companion object {
        @JvmStatic fun intent(context: Context): Intent = Intent(context, ProductTrackpadActivity::class.java)
        private val BRIGHTNESS = listOf(5, 10, 20, 30)
    }

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var prefs: SharedPreferences
    private lateinit var ui: ProductTheme
    private lateinit var parts: ProductComponents
    private lateinit var surface: TrackpadSurface
    private lateinit var root: FrameLayout
    private lateinit var column: LinearLayout
    private lateinit var note: LinearLayout
    private lateinit var noteLine: TextView
    private lateinit var again: View
    private lateinit var askMac: View
    private var macRequest: PermissionRequestRecord? = null
    private val macRequestListener: (PermissionRequestRecord?) -> Unit = { record ->
        val granted = record?.request?.category == PermissionCategory.MAC_ACCESSIBILITY && record.snapshot.permissionGranted
        val before = macRequest
        macRequest = record
        if (granted && before?.snapshot?.permissionGranted != true && state.reasonKey == "permission_denied") port?.begin()
        refreshChrome()
    }
    private lateinit var rotate: ProductIconFrame
    private lateinit var left: View
    private lateinit var right: View
    private lateinit var menu: ScrollView
    private lateinit var target: TextView
    private lateinit var macBrightness: ProductSlider
    private lateinit var directions: ProductSegments
    private lateinit var recognizer: TrackpadRecognizer

    private var port: ProductTrackpadPort? = null
    private var stopObserving: (() -> Unit)? = null
    private var state = TrackpadPortState(false, false, false, 0L, "", "unavailable")
    private var stateKnown = false
    private var worked = false
    private var generation: Long? = null
    private var resumed = false
    private var saved: SavedWindow? = null
    private var cancelling = false
    private var event: String? = null
    private var unavailable = false
    private var mac = MacControlUiState(message = "")
    private val macObserver: (MacControlUiState) -> Unit = { next ->
        mac = next
        showMac()
        next.adjustmentFailure?.let { parts.toast(it) }
    }

    private val adapter = PortAdapter()
    private val coalescer = TrackpadCoalescer(adapter)
    private val leave = Runnable { finish() }

    private class SavedWindow(
        val brightness: Float, val keepOn: Boolean, val behavior: Int, val uiFlags: Int, val cutout: Int,
        val statusVisible: Boolean, val navigationVisible: Boolean,
    )

    private val brightnessPercent get() = prefs.getInt("brightnessPercent", 10)
    private val keepScreenOn get() = prefs.getBoolean("keepScreenOn", false)
    private val naturalScroll get() = prefs.getBoolean("naturalScroll", true)
    private val direction get() = ReverseScreenOrientation.from(prefs.getString("orientation", null))

    private fun dp(value: Int) = ui.dp(value)
    private fun linkReady() = port != null && ProductTrackpadChrome.ready(state)
    private fun ready() = resumed && linkReady()
    private val menuOpen get() = menu.visibility == View.VISIBLE

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = getSharedPreferences("product_trackpad", Context.MODE_PRIVATE)
        ui = ProductTheme(this)
        parts = ProductComponents(this, ui)
        window.setBackgroundDrawable(ui.screen())
        surface = TrackpadSurface(this, ui.accent).apply {
            menuLabel = UiText.text("메뉴")
            exitLabel = UiText.text("종료", "screen")
            contentDescription = UiText.text("트랙패드 터치 영역, 뒤로 가기로 종료")
            onMenuAction = { setMenu(true) }
            onExitAction = { finish() }
            sizeChanged = { releaseAll() }
            onBlockedDown = { setMenu(false) }
            frames = { frame ->
                if (event != null) { event = null; refreshChrome() }
                recognizer.handle(frame)
            }
        }
        root = FrameLayout(this).apply { background = ui.screen() }
        column = parts.column()
        column.addView(buildBar(), LinearLayout.LayoutParams(-1, -2))
        column.addView(FrameLayout(this).apply {
            addView(surface, FrameLayout.LayoutParams(-1, -1))
            addView(buildNote(), FrameLayout.LayoutParams(-1, -2, Gravity.CENTER).apply { setMargins(dp(24), 0, dp(24), 0) })
        }, LinearLayout.LayoutParams(-1, 0, 1f))
        left = heldHalf(UiText.text("왼쪽 클릭"), TrackpadButton.LEFT)
        right = heldHalf(UiText.text("오른쪽 클릭"), TrackpadButton.RIGHT)
        column.addView(parts.clickHalves(left, right), LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(10), 0, dp(10), 0) })
        root.addView(column, FrameLayout.LayoutParams(-1, -1))
        root.addView(buildMenu())
        root.setOnApplyWindowInsetsListener { _, insets ->
            val box = if (Build.VERSION.SDK_INT >= 30)
                insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()).let { intArrayOf(it.left, it.top, it.right, it.bottom) }
            else legacyInsets(insets)
            column.setPadding(box[0], box[1], box[2], maxOf(box[3], dp(if (landscape()) 10 else 26)))
            menu.layoutParams = (menu.layoutParams as FrameLayout.LayoutParams).apply {
                setMargins(box[0] + dp(12), box[1] + dp(56), box[2] + dp(12), box[3] + dp(12))
            }
            insets
        }
        setContentView(root)
        rebuildRecognizer()
        applyOrientation()

        val factory = ProductTrackpadPorts.create
        if (factory == null) {
            unavailable = true
            handler.postDelayed(leave, 3_000)
        } else {
            val created = factory()
            port = created
            stopObserving = created.observe { s -> handler.post { if (port === created) onPortState(s) } }
        }
        MacPermissionRequests.addListener(macRequestListener)
        refreshChrome()
    }

    @Suppress("DEPRECATION")
    private fun legacyInsets(insets: WindowInsets): IntArray {
        val cut = insets.displayCutout
        return intArrayOf(maxOf(insets.systemWindowInsetLeft, cut?.safeInsetLeft ?: 0), maxOf(insets.systemWindowInsetTop, cut?.safeInsetTop ?: 0),
            maxOf(insets.systemWindowInsetRight, cut?.safeInsetRight ?: 0), maxOf(insets.systemWindowInsetBottom, cut?.safeInsetBottom ?: 0))
    }

    private fun onPortState(next: TrackpadPortState) {
        if (port == null) return
        val before = linkReady()
        val nextReady = ProductTrackpadChrome.ready(next)
        val generationChanged = generation != null && generation != next.generation
        if (generationChanged || before != nextReady) releaseAll()
        state = next
        stateKnown = true
        generation = next.generation
        event = when {
            !nextReady -> null
            generationChanged -> UiText.text("연결이 바뀌어 입력이 끊겼어요")
            !before && worked -> UiText.text("다시 연결됐어요")
            else -> event
        }
        if (nextReady) worked = true
        refreshChrome()
    }

    private inner class PortAdapter : TrackpadSink {
        private val buttons = TrackpadButtons { button, down -> port?.button(button, down) }
        private var scrolling = false
        var releasing = false

        private fun open() = ready() && !releasing

        override fun move(dx: Double, dy: Double) { if (open()) port?.move(dx, dy) }

        override fun scroll(dx: Double, dy: Double, phase: TrackpadScrollPhase) {
            when (phase) {
                TrackpadScrollPhase.BEGIN -> { if (!open()) return; scrolling = true }
                TrackpadScrollPhase.CHANGE -> if (!open() || !scrolling) return
                TrackpadScrollPhase.END -> { if (!scrolling) return; scrolling = false }
            }
            port?.scroll(dx, dy, phase)
        }

        override fun button(button: TrackpadButton, down: Boolean) {
            if (!down || open()) buttons.set(button, down)
        }

        fun held(button: TrackpadButton) = buttons.held(button)
        override fun click(button: TrackpadButton) { if (open() && !held(button)) port?.click(button) }
        override fun menuRequested() { setMenu(true) }

        override fun cancelled() { port?.cancelGesture() }

        fun releaseHeld() {
            if (scrolling) { scrolling = false; port?.scroll(0.0, 0.0, TrackpadScrollPhase.END) }
            buttons.releaseAll()
        }
    }

    private fun releaseAll() {
        if (cancelling) return
        cancelling = true
        adapter.releasing = true
        surface.forget()
        try {
            coalescer.discardPending()
            adapter.releaseHeld()
            if (::recognizer.isInitialized) recognizer.reset()
            else adapter.cancelled()
        } finally {
            adapter.releasing = false
            cancelling = false
        }
    }

    private fun rebuildRecognizer() {
        if (::recognizer.isInitialized) releaseAll()
        recognizer = TrackpadRecognizer(TrackpadConfig(resources.displayMetrics.density, naturalScroll = naturalScroll), coalescer, adapter::held)
    }

    private fun heldHalf(label: String, which: TrackpadButton) = View(this).apply {
        contentDescription = label
        accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.Button"
            }
        }
        setOnClickListener { if (menuOpen) setMenu(false) else adapter.click(which) }
        setOnTouchListener { view, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> if (menuOpen) setMenu(false) else {
                    coalescer.button(which, true)
                    view.drawableHotspotChanged(event.x, event.y)
                    view.isPressed = view.isEnabled
                }
                MotionEvent.ACTION_UP -> { coalescer.button(which, false); view.isPressed = false }
                MotionEvent.ACTION_CANCEL -> { adapter.button(which, false); view.isPressed = false }
            }
            true
        }
    }

    private fun buildBar(): View {
        rotate = parts.iconButton("rotate", "", ui.secondary) { turn() }
        val more = parts.iconButton("more", UiText.text("더 보기"), ui.secondary) { setMenu(!menuOpen) }
        return parts.controlBar(listOf(rotate, more)) { finish() }
    }

    private fun buildNote(): View {
        noteLine = parts.line("").apply { gravity = Gravity.CENTER; accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
        again = parts.smallButton(UiText.text("다시 시작")) { port?.begin() }
        askMac = parts.smallButton(UiText.text("Mac에 요청")) { MacPermissionRequests.request(PermissionCategory.MAC_ACCESSIBILITY) }
        note = parts.column().apply {
            gravity = Gravity.CENTER_HORIZONTAL
            addView(noteLine, LinearLayout.LayoutParams(-2, -2))
            for (button in listOf(again, askMac)) addView(button, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(12) })
        }
        return note
    }

    private fun buildMenu(): ScrollView {
        target = parts.caption("")
        macBrightness = parts.slider("sun", UiText.text("Mac 밝기")).apply {
            onStart = { MacControlClient.beginSliderInteraction(MacControlAction.SET_BRIGHTNESS) }
            onChange = { value, finished -> MacControlClient.setBrightness(value, finished) }
        }
        directions = parts.segments(ReverseScreenOrientation.entries.map(ProductTrackpadChrome::orientation), direction.ordinal, UiText.text("화면 회전")) {
            orient(ReverseScreenOrientation.entries[it])
        }
        val levels = parts.segments(BRIGHTNESS.map { "$it%" }, BRIGHTNESS.indexOf(brightnessPercent), UiText.text("폰 밝기")) {
            prefs.edit().putInt("brightnessPercent", BRIGHTNESS[it]).apply()
            if (resumed) applyBrightness()
        }
        val inset = dp(ProductPlace.PANEL.start)
        fun side(top: Int = 0) = LinearLayout.LayoutParams(-1, -2).apply { setMargins(inset, dp(top), inset, 0) }
        menu = parts.floating(
            target.apply { layoutParams = side(8) },
            parts.caption(UiText.text("Mac 밝기")).apply { layoutParams = side(12) },
            macBrightness.apply { layoutParams = side() },
            parts.caption(UiText.text("폰 밝기")).apply { layoutParams = side(4) },
            levels.apply { layoutParams = side(8) },
            parts.caption(UiText.text("화면 회전")).apply { layoutParams = side(16) },
            directions.apply { layoutParams = side(8) },
            parts.space(8),
            parts.switchRow(UiText.text("화면 켜 둠"), keepScreenOn) {
                prefs.edit().putBoolean("keepScreenOn", it).apply()
                if (resumed) applyKeepOn()
            },
            parts.switchRow(UiText.text("자연 스크롤"), naturalScroll) {
                prefs.edit().putBoolean("naturalScroll", it).apply()
                rebuildRecognizer()
            }).apply { visibility = View.GONE }
        return menu
    }

    private fun showMac() {
        val session = mac.connected && mac.supported
        macBrightness.show(mac.brightness, session && mac.brightness != null, null,
            mac.brightnessError?.takeIf { session }?.let(MacControlErrorWords::short) ?: UiText.text("Mac 연결 필요").takeIf { !session })
    }

    private fun refreshChrome() {
        val asked = ProductTrackpadChrome.waitsForMac(state, macRequest)
        val status = if (asked) UiText.text("Mac에 요청했어요. Mac에 뜬 알림이나 Mac의 Doppel 설정 > 권한 및 제어에서 허용해 주세요")
            else ProductTrackpadChrome.status(!unavailable, stateKnown, state)
        val ready = linkReady()
        val words = if (ready) event else status
        if (words != null && noteLine.text.toString() != words) noteLine.text = words
        note.visibility = if (words == null) View.GONE else View.VISIBLE
        val asks = port != null && stateKnown && !asked && MacPermissionRequests.supported && state.reasonKey == "permission_denied"
        askMac.visibility = if (asks) View.VISIBLE else View.GONE
        again.visibility = if (port != null && stateKnown && !ready && !asks && ProductTrackpadChrome.canRestart(state)) View.VISIBLE else View.GONE
        target.text = ProductTrackpadChrome.line(ProductTrackpadChrome.target(state, stateKnown), status)
        parts.showIcon(rotate, "rotate", ProductTrackpadChrome.turn(landscape()), ui.secondary)
        for (half in listOf(left, right)) half.isEnabled = ready || menuOpen
    }

    private fun setMenu(open: Boolean) {
        releaseAll()
        if (open) directions.show(direction.ordinal)
        surface.inputEnabled = !open
        val pad = surface.parent as ViewGroup
        pad.importantForAccessibility = if (open) View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS else View.IMPORTANT_FOR_ACCESSIBILITY_AUTO
        pad.descendantFocusability = if (open) ViewGroup.FOCUS_BLOCK_DESCENDANTS else ViewGroup.FOCUS_BEFORE_DESCENDANTS
        menu.visibility = if (open) View.VISIBLE else View.GONE
        refreshChrome()
    }

    private fun landscape() = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    private fun turn() = orient(if (landscape()) ReverseScreenOrientation.PORTRAIT else ReverseScreenOrientation.LANDSCAPE)

    private fun orient(next: ReverseScreenOrientation) {
        setMenu(false)
        prefs.edit().putString("orientation", next.key).apply()
        applyOrientation()
    }

    private fun applyOrientation() {
        requestedOrientation = direction.request
    }

    private fun lowBrightness(windowOverride: Float): Float {
        val limit = brightnessPercent / 100f
        return if (windowOverride >= 0f) minOf(limit, windowOverride) else limit
    }

    private fun applyBrightness() {
        val lp = window.attributes
        lp.screenBrightness = lowBrightness(saved?.brightness ?: lp.screenBrightness)
        window.attributes = lp
    }

    private fun applyKeepOn() {
        if (keepScreenOn) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    private fun hideBars() {
        if (Build.VERSION.SDK_INT >= 30) {
            window.insetsController?.let {
                it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                it.hide(WindowInsets.Type.systemBars())
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
        }
    }

    private fun applyWindow() {
        val lp = window.attributes
        if (saved == null) {
            val behavior = if (Build.VERSION.SDK_INT >= 30) window.insetsController?.systemBarsBehavior ?: 0 else 0
            @Suppress("DEPRECATION") val flags = window.decorView.systemUiVisibility
            val cutout = if (Build.VERSION.SDK_INT >= 28) lp.layoutInDisplayCutoutMode else 0
            val insets = if (Build.VERSION.SDK_INT >= 30) window.decorView.rootWindowInsets else null
            val status = if (Build.VERSION.SDK_INT >= 30) insets?.isVisible(WindowInsets.Type.statusBars()) ?: true else true
            val navigation = if (Build.VERSION.SDK_INT >= 30) insets?.isVisible(WindowInsets.Type.navigationBars()) ?: true else true
            saved = SavedWindow(lp.screenBrightness, (lp.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) != 0,
                behavior, flags, cutout, status, navigation)
        }
        lp.screenBrightness = lowBrightness(saved?.brightness ?: lp.screenBrightness)
        if (Build.VERSION.SDK_INT >= 28) lp.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        window.attributes = lp
        applyKeepOn()
        hideBars()
    }

    private fun restoreWindow() {
        val s = saved ?: return
        saved = null
        val lp = window.attributes
        lp.screenBrightness = s.brightness
        if (Build.VERSION.SDK_INT >= 28) lp.layoutInDisplayCutoutMode = s.cutout
        window.attributes = lp
        if (s.keepOn) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= 30) {
            window.insetsController?.let {
                var show = 0
                var hide = 0
                if (s.statusVisible) show = show or WindowInsets.Type.statusBars() else hide = hide or WindowInsets.Type.statusBars()
                if (s.navigationVisible) show = show or WindowInsets.Type.navigationBars() else hide = hide or WindowInsets.Type.navigationBars()
                if (show != 0) it.show(show)
                if (hide != 0) it.hide(hide)
                it.systemBarsBehavior = s.behavior
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = s.uiFlags
        }
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        applyWindow()
        if (port == null) ProductTrackpadPorts.create?.invoke()?.let { created ->
            port = created
            stopObserving = created.observe { s -> handler.post { if (port === created) onPortState(s) } }
        }
        port?.begin()
        MacControlClient.addListener(macObserver)
        refreshChrome()
    }

    override fun onPause() {
        resumed = false
        worked = false
        MacControlClient.removeListener(macObserver)
        MacControlClient.flushSliders()
        setMenu(false)
        closePort()
        restoreWindow()
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) releaseAll() else if (resumed) hideBars()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        releaseAll()
        if (resumed) hideBars()
        refreshChrome()
    }

    private fun closePort() {
        stopObserving?.invoke(); stopObserving = null
        if (::recognizer.isInitialized) releaseAll()
        port?.close()
        port = null
    }

    override fun finish() {
        closePort()
        super.finish()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        MacPermissionRequests.removeListener(macRequestListener)
        closePort()
        restoreWindow()
        super.onDestroy()
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onBackPressed() = back()

    private fun back() { if (menuOpen) setMenu(false) else finish() }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_ESCAPE) { back(); return true }
        return super.onKeyDown(keyCode, event)
    }

}

internal object ProductTrackpadChrome {
    fun ready(s: TrackpadPortState) = s.connected && s.supported && s.active

    fun message(s: TrackpadPortState): String = when (s.reasonKey) {
        "acquiring" -> UiText.text("입력을 준비하고 있어요")
        "permission_denied" -> UiText.text("Mac에서 손쉬운 사용을 허용해 주세요")
        "unsupported" -> UiText.text("이 Mac은 입력을 지원하지 않아요")
        "lease_busy" -> UiText.text("다른 기기가 입력 중이에요")
        "secure_input" -> UiText.text("보안 입력 중에는 쓸 수 없어요")
        "locked" -> UiText.text("Mac 화면이 잠겨 있어요")
        "disconnected" -> UiText.text("연결이 끊겼어요")
        "expired" -> UiText.text("입력 시간이 지나 다시 시작해야 해요")
        else -> when {
            !s.connected -> UiText.text("연결이 끊겼어요")
            !s.supported -> UiText.text("이 Mac은 입력을 지원하지 않아요")
            else -> UiText.text("지금은 입력을 쓸 수 없어요")
        }
    }

    fun waitsForMac(s: TrackpadPortState, request: PermissionRequestRecord?) = s.reasonKey == "permission_denied" &&
        request?.request?.category == PermissionCategory.MAC_ACCESSIBILITY && request.snapshot.status.pending

    fun canRestart(s: TrackpadPortState) = s.reasonKey != "acquiring" && s.reasonKey != "unsupported" && s.supported

    fun target(s: TrackpadPortState, known: Boolean): String = s.targetName.takeIf { known && it.isNotBlank() } ?: UiText.text("Mac")

    fun status(available: Boolean, known: Boolean, s: TrackpadPortState): String = when {
        !available -> UiText.text("지금은 트랙패드를 쓸 수 없어요")
        !known -> UiText.text("연결 확인 중")
        ready(s) -> UiText.text("연결됨")
        else -> message(s)
    }

    fun line(target: String, status: String) = UiText.format("{0}, {1}", target, status)

    fun turn(landscape: Boolean) = UiText.text(if (landscape) "세로로 쓰기" else "가로로 쓰기")

    fun orientation(value: ReverseScreenOrientation): String = UiText.text(when (value) {
        ReverseScreenOrientation.AUTO -> "자동"
        ReverseScreenOrientation.PORTRAIT -> "세로"
        ReverseScreenOrientation.LANDSCAPE -> "가로"
    })
}
