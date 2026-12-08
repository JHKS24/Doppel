package local.androidrelay.companion.product

import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText

class ProductTrackpadActivity : local.androidrelay.companion.LocalizedActivity() {
    companion object {
        @JvmStatic fun intent(context: Context): Intent = Intent(context, ProductTrackpadActivity::class.java)
    }

    override val darkSurface: Boolean get() = true

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var prefs: SharedPreferences
    private lateinit var ui: ProductTheme
    private lateinit var surface: TrackpadSurface
    private lateinit var root: FrameLayout
    private lateinit var column: LinearLayout
    private lateinit var touchFrame: FrameLayout
    private lateinit var menu: LinearLayout
    private lateinit var statusBlock: LinearLayout
    private lateinit var statusLine: TextView
    private lateinit var detailLine: TextView
    private lateinit var leftButton: TextView
    private lateinit var rightButton: TextView
    private lateinit var orientationButton: TextView
    private lateinit var brightnessButton: TextView
    private lateinit var keepButton: TextView
    private lateinit var naturalButton: TextView
    private lateinit var recognizer: TrackpadRecognizer

    private var port: ProductTrackpadPort? = null
    private var stopObserving: (() -> Unit)? = null
    private var state = TrackpadPortState(false, false, false, 0L, "", "unavailable")
    private var stateKnown = false
    private var generation: Long? = null
    private var resumed = false
    private var saved: SavedWindow? = null
    private var cancelling = false
    private var event: String? = null
    private var unavailable = false
    private var areaWidthDp = 0; private var areaHeightDp = 0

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
    private val orientationMode get() = prefs.getString("orientation", "auto") ?: "auto"

    private fun dp(value: Int) = (value * resources.displayMetrics.density).toInt()
    private fun linkReady() = port != null && ProductTrackpadChrome.ready(state)
    private fun ready() = resumed && linkReady()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = getSharedPreferences("product_trackpad", Context.MODE_PRIVATE)
        ui = ProductTheme(this)
        window.setBackgroundDrawable(ColorDrawable(Color.BLACK))
        surface = TrackpadSurface(this).apply {
            menuLabel = UiText.text("메뉴")
            exitLabel = UiText.text("종료")
            contentDescription = UiText.text("트랙패드 터치 영역, 뒤로 가기로 종료")
            onMenuAction = { showMenu() }
            onExitAction = { finish() }
            sizeChanged = { releaseAll() }
            onBlockedDown = { hideMenuNow() }
            frames = { frame -> recognizer.handle(frame) }
        }
        root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        column.addView(buildChrome(), LinearLayout.LayoutParams(-1, -2))
        touchFrame = FrameLayout(this).apply {
            background = GradientDrawable().apply { setColor(Color.BLACK); setStroke(dp(2), ui.accent); cornerRadius = dp(12).toFloat() }
            setPadding(dp(2), dp(2), dp(2), dp(2))
            addView(surface, FrameLayout.LayoutParams(-1, -1))
            addOnLayoutChangeListener { _, l, t, r, b, _, _, _, _ -> areaChanged(r - l - dp(4), b - t - dp(4)) }
        }
        column.addView(touchFrame, LinearLayout.LayoutParams(-1, 0, 1f).apply { setMargins(dp(8), dp(4), dp(8), dp(4)) })
        column.addView(row(heldButton(UiText.text("왼쪽 클릭"), TrackpadButton.LEFT).also { leftButton = it },
            heldButton(UiText.text("오른쪽 클릭"), TrackpadButton.RIGHT).also { rightButton = it }),
            LinearLayout.LayoutParams(-1, -2).apply { setMargins(dp(5), 0, dp(5), dp(4)) })
        root.addView(column, FrameLayout.LayoutParams(-1, -1))
        root.addView(buildMenu(), FrameLayout.LayoutParams(-1, -2, Gravity.CENTER).apply { setMargins(dp(12), 0, dp(12), 0) })
        root.setOnApplyWindowInsetsListener { _, insets ->
            val box = if (Build.VERSION.SDK_INT >= 30)
                insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()).let { intArrayOf(it.left, it.top, it.right, it.bottom) }
            else legacyInsets(insets)
            column.setPadding(box[0], box[1], box[2], box[3])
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
        refreshChrome()
    }

    @Suppress("DEPRECATION")
    private fun legacyInsets(insets: WindowInsets): IntArray {
        val cut = insets.displayCutout
        return intArrayOf(maxOf(insets.systemWindowInsetLeft, cut?.safeInsetLeft ?: 0), maxOf(insets.systemWindowInsetTop, cut?.safeInsetTop ?: 0),
            maxOf(insets.systemWindowInsetRight, cut?.safeInsetRight ?: 0), maxOf(insets.systemWindowInsetBottom, cut?.safeInsetBottom ?: 0))
    }

    private fun areaChanged(widthPx: Int, heightPx: Int) {
        val density = resources.displayMetrics.density
        val w = (widthPx / density).toInt(); val h = (heightPx / density).toInt()
        if (w == areaWidthDp && h == areaHeightDp) return
        areaWidthDp = w; areaHeightDp = h
        handler.post { if (!isFinishing) refreshChrome() }
    }


    private fun onPortState(next: TrackpadPortState) {
        if (port == null) return
        val before = linkReady()
        val nextReady = ProductTrackpadChrome.ready(next)
        val generationChanged = generation != null && generation != next.generation
        if (generationChanged || before != nextReady) releaseAll()
        val first = !stateKnown
        state = next
        stateKnown = true
        generation = next.generation
        event = when {
            !nextReady -> null
            generationChanged -> UiText.text("연결이 바뀌어 입력이 끊겼어요")
            !before && !first -> UiText.text("다시 연결됐어요")
            else -> event
        }
        refreshChrome()
    }

    private inner class PortAdapter : TrackpadSink {
        private val down = HashSet<TrackpadButton>()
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
            if (down) { if (!open()) return; this.down += button }
            else if (!this.down.remove(button)) return
            port?.button(button, down)
        }

        override fun click(button: TrackpadButton) { if (open()) port?.click(button) }
        override fun menuRequested() { showMenu() }

        override fun cancelled() { port?.cancelGesture() }

        fun releaseHeld() {
            if (scrolling) { scrolling = false; port?.scroll(0.0, 0.0, TrackpadScrollPhase.END) }
            for (b in down.toList()) port?.button(b, false)
            down.clear()
        }
    }

    private fun releaseAll() {
        if (cancelling) return
        cancelling = true
        adapter.releasing = true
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
        recognizer = TrackpadRecognizer(TrackpadConfig(resources.displayMetrics.density, naturalScroll = naturalScroll), coalescer)
    }


    private fun textView(size: Float, color: Int) = TextView(this).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size); setTextColor(color)
        typeface = Typeface.create("sans-serif", Typeface.NORMAL)
    }

    private fun chip(label: String): TextView = TextView(this).apply {
        text = label
        gravity = Gravity.CENTER
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        setTextColor(0xFFE5E5EA.toInt())
        minimumHeight = dp(48)
        maxLines = 2
        setPadding(dp(8), dp(6), dp(8), dp(6))
        background = GradientDrawable().apply { setColor(0xFF2C2C2E.toInt()); cornerRadius = dp(10).toFloat() }
        isClickable = true
        isFocusable = true
    }

    private fun row(vararg views: View) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        views.forEach { addView(it, LinearLayout.LayoutParams(0, -2, 1f).apply { setMargins(dp(3), dp(3), dp(3), dp(3)) }) }
    }

    private fun heldButton(label: String, which: TrackpadButton): TextView = chip(label).apply {
        setOnTouchListener { v, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { coalescer.flush(); adapter.button(which, true); v.alpha = .65f }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> { adapter.button(which, false); v.alpha = 1f }
            }
            true
        }
        setOnClickListener { adapter.click(which) }
    }

    private fun buildChrome(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(8), dp(4), dp(8), dp(4))
        setBackgroundColor(0xFF1C1C1E.toInt())
        addView(chip("✕").apply { contentDescription = UiText.text("종료"); setOnClickListener { finish() } }, LinearLayout.LayoutParams(dp(48), dp(48)))
        statusLine = textView(14f, 0xFFE5E5EA.toInt()).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.END
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
        detailLine = textView(12f, 0xFF8E8E93.toInt()).apply { maxLines = 1; ellipsize = TextUtils.TruncateAt.END }
        statusBlock = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48); setPadding(dp(8), 0, dp(8), 0)
            addView(statusLine); addView(detailLine)
            setOnClickListener { if (port != null && !linkReady() && ProductTrackpadChrome.canRestart(state)) port?.begin() }
        }
        addView(statusBlock, LinearLayout.LayoutParams(0, -2, 1f))
        orientationButton = chip("").apply { setOnClickListener { cycleOrientation() } }
        addView(orientationButton, LinearLayout.LayoutParams(-2, dp(48)))
        addView(chip("⋯").apply { contentDescription = UiText.text("더 보기"); setOnClickListener { showMenu() } },
            LinearLayout.LayoutParams(dp(48), dp(48)).apply { marginStart = dp(6) })
    }

    private fun buildMenu(): LinearLayout {
        brightnessButton = chip("").apply { setOnClickListener { cycleBrightness() } }
        keepButton = chip("").apply { setOnClickListener { toggleKeepOn() } }
        naturalButton = chip("").apply { setOnClickListener { toggleNatural() } }
        menu = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
            setPadding(dp(5), dp(5), dp(5), dp(5))
            background = GradientDrawable().apply { setColor(0xFF1C1C1E.toInt()); cornerRadius = dp(14).toFloat(); setStroke(dp(1), ui.border) }
            addView(row(brightnessButton, keepButton, naturalButton))
            addView(row(chip(UiText.text("닫기")).apply { setOnClickListener { hideMenuNow() } }))
        }
        return menu
    }

    private fun refreshMenu() {
        brightnessButton.text = UiText.format("밝기 {0}%", brightnessPercent)
        keepButton.text = if (keepScreenOn) UiText.text("화면 켜 둠 켬") else UiText.text("화면 켜 둠 끔")
        naturalButton.text = if (naturalScroll) UiText.text("자연 스크롤 켬") else UiText.text("자연 스크롤 끔")
    }

    private fun refreshChrome() {
        val status = ProductTrackpadChrome.status(!unavailable, stateKnown, state, event)
        statusLine.text = ProductTrackpadChrome.line(ProductTrackpadChrome.target(state, stateKnown), status)
        detailLine.text = ProductTrackpadChrome.detail(areaWidthDp, areaHeightDp)
        val restart = port != null && stateKnown && !linkReady() && ProductTrackpadChrome.canRestart(state)
        statusBlock.isClickable = restart
        statusBlock.contentDescription = if (restart) UiText.format("{0}, 눌러서 다시 시작", statusLine.text) else null
        orientationButton.text = ProductTrackpadChrome.orientation(orientationMode)
        val enabled = linkReady()
        for (button in listOf(leftButton, rightButton)) { button.isEnabled = enabled; button.alpha = if (enabled) 1f else .45f }
        refreshMenu()
    }

    private fun showMenu() {
        releaseAll()
        surface.inputEnabled = false
        refreshMenu()
        menu.visibility = View.VISIBLE
    }

    private fun hideMenuNow() {
        releaseAll()
        menu.visibility = View.GONE
        surface.inputEnabled = true
    }

    private fun cycleOrientation() {
        val next = when (orientationMode) { "auto" -> "portrait"; "portrait" -> "landscape"; else -> "auto" }
        prefs.edit().putString("orientation", next).apply()
        releaseAll()
        applyOrientation()
        refreshChrome()
    }

    private fun cycleBrightness() {
        val options = listOf(5, 10, 20, 30)
        prefs.edit().putInt("brightnessPercent", options[(options.indexOf(brightnessPercent) + 1) % options.size]).apply()
        if (resumed) applyBrightness()
        refreshMenu()
    }

    private fun toggleKeepOn() {
        prefs.edit().putBoolean("keepScreenOn", !keepScreenOn).apply()
        if (resumed) applyKeepOn()
        refreshMenu()
    }

    private fun toggleNatural() {
        prefs.edit().putBoolean("naturalScroll", !naturalScroll).apply()
        rebuildRecognizer()
        refreshMenu()
    }


    private fun applyOrientation() {
        requestedOrientation = when (orientationMode) {
            "portrait" -> ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT
            "landscape" -> ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE
            else -> ActivityInfo.SCREEN_ORIENTATION_FULL_USER
        }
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
        refreshChrome()
    }

    override fun onPause() {
        resumed = false
        releaseAll()
        closePort()
        menu.visibility = View.GONE
        surface.inputEnabled = true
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
        closePort()
        restoreWindow()
        super.onDestroy()
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onBackPressed() { finish() }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_ESCAPE) { finish(); return true }
        return super.onKeyDown(keyCode, event)
    }
}

internal object ProductTrackpadChrome {
    fun ready(s: TrackpadPortState) = s.connected && s.supported && s.active

    fun message(s: TrackpadPortState): String = when (s.reasonKey) {
        "acquiring" -> UiText.text("입력을 준비하고 있어요")
        "permission_denied" -> UiText.text("컴퓨터에서 입력 권한을 허용해 주세요")
        "unsupported" -> UiText.text("이 컴퓨터는 입력을 지원하지 않아요")
        "lease_busy" -> UiText.text("다른 기기가 입력 중이에요")
        "secure_input" -> UiText.text("보안 입력 중에는 쓸 수 없어요")
        "locked" -> UiText.text("컴퓨터 화면이 잠겨 있어요")
        "disconnected" -> UiText.text("연결이 끊겼어요")
        "expired" -> UiText.text("입력 시간이 지나 다시 시작해야 해요")
        else -> when {
            !s.connected -> UiText.text("연결이 끊겼어요")
            !s.supported -> UiText.text("이 컴퓨터는 입력을 지원하지 않아요")
            else -> UiText.text("지금은 입력을 쓸 수 없어요")
        }
    }

    fun canRestart(s: TrackpadPortState) = s.reasonKey != "acquiring" && s.reasonKey != "unsupported" && s.supported

    fun target(s: TrackpadPortState, known: Boolean): String = s.targetName.takeIf { known && it.isNotBlank() } ?: UiText.text("Mac")

    fun status(available: Boolean, known: Boolean, s: TrackpadPortState, event: String?): String = when {
        !available -> UiText.text("지금은 트랙패드를 쓸 수 없어요")
        !known -> UiText.text("연결 확인 중")
        ready(s) -> event?.let { UiText.format("연결됨, {0}", it) } ?: UiText.text("연결됨")
        canRestart(s) -> UiText.format("{0}, 눌러서 다시 시작", message(s))
        else -> message(s)
    }

    fun line(target: String, status: String) = UiText.format("{0}: {1}", target, status)

    fun detail(widthDp: Int, heightDp: Int): String =
        if (widthDp > 0 && heightDp > 0) UiText.format("트랙패드 모드, 테두리 안 {0}×{1}dp가 터치 영역", widthDp, heightDp)
        else UiText.text("트랙패드 모드, 테두리 안이 터치 영역")

    fun orientation(mode: String): String = when (mode) {
        "portrait" -> UiText.text("회전 세로")
        "landscape" -> UiText.text("회전 가로")
        else -> UiText.text("회전 자동")
    }
}
