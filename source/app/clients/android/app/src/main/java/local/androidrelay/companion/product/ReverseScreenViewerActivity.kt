package local.androidrelay.companion.product

import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowInsets
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.ReverseScreenStatus
import java.util.UUID

internal enum class ReverseScreenPhase { CONNECTING, LIVE, ENDED }

internal enum class ReverseScreenOrientation(val key: String) {
    AUTO("auto"), PORTRAIT("portrait"), LANDSCAPE("landscape");

    val request get() = when (this) {
        PORTRAIT -> ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT
        LANDSCAPE -> ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE
        AUTO -> ActivityInfo.SCREEN_ORIENTATION_FULL_USER
    }

    companion object { fun from(key: String?) = values().firstOrNull { it.key == key } ?: AUTO }
}

internal object ReverseScreenChrome {
    const val CONNECTING_STATUS = ReverseScreenStatus.CONNECTING
    fun phase(status: String) = when (status) {
        CONNECTING_STATUS -> ReverseScreenPhase.CONNECTING
        in ReverseScreenStatus.LIVE -> ReverseScreenPhase.LIVE
        else -> ReverseScreenPhase.ENDED
    }
    fun resumesWhenMacReturns(status: String) = status !in ReverseScreenStatus.NEEDS_OWNER
    fun connection(phase: ReverseScreenPhase, status: String, width: Int, height: Int): String = when (phase) {
        ReverseScreenPhase.LIVE -> if (width > 0 && height > 0) UiText.format("Mac 화면 연결됨, {0}×{1}", width, height)
            else UiText.text("Mac 화면 연결됨")
        ReverseScreenPhase.CONNECTING -> UiText.text(CONNECTING_STATUS)
        ReverseScreenPhase.ENDED -> UiText.format("{0} (메뉴에서 다시 연결)", UiText.text(status))
    }
    fun mode(control: Boolean, mode: ReverseScreenPointerMode): String = when {
        !control -> UiText.text("보기 전용")
        mode == ReverseScreenPointerMode.DIRECT -> UiText.text("직접 마우스")
        else -> UiText.text("트랙패드")
    }
    fun area(control: Boolean, mode: ReverseScreenPointerMode, phase: ReverseScreenPhase): String = when {
        !control -> UiText.text("입력 없음")
        phase != ReverseScreenPhase.LIVE -> UiText.text("조작 영역 대기 중")
        mode == ReverseScreenPointerMode.DIRECT -> UiText.text("테두리 안 Mac 화면이 조작 영역")
        else -> UiText.text("테두리 안 전체가 트랙패드")
    }
    fun detail(control: Boolean, mode: ReverseScreenPointerMode, phase: ReverseScreenPhase) =
        UiText.format("{0}, {1}", mode(control, mode), area(control, mode, phase))
    fun help(control: Boolean, mode: ReverseScreenPointerMode): String = when {
        !control -> UiText.text("메뉴에서 조작을 허용하면 마우스와 키보드를 쓸 수 있어요")
        mode == ReverseScreenPointerMode.DIRECT -> UiText.text("탭하면 클릭, 끌면 드래그, 두 손가락이면 스크롤")
        else -> UiText.text("한 손가락 이동, 탭은 클릭, 두 손가락 탭은 오른쪽 클릭, 두 손가락 스크롤")
    }
    fun button(mode: ReverseScreenPointerMode, button: Int, armed: Boolean): String = when {
        button == 0 -> UiText.text("클릭")
        mode == ReverseScreenPointerMode.TRACKPAD -> UiText.text("오른쪽 클릭")
        armed -> UiText.text("다음 터치 오른쪽 클릭")
        else -> UiText.text("오른쪽 클릭 준비")
    }
    fun buttonDescription(mode: ReverseScreenPointerMode, button: Int): String = when {
        mode == ReverseScreenPointerMode.DIRECT && button == 1 -> UiText.text("다음 터치를 오른쪽 클릭으로 보내요")
        button == 0 -> UiText.text("커서 위치에서 클릭, 누르고 있으면 드래그")
        else -> UiText.text("커서 위치에서 오른쪽 클릭, 누르고 있으면 계속 눌러요")
    }
    fun textHint(control: Boolean, unicode: Boolean): String = when {
        !control -> UiText.text("조작을 허용하면 입력할 수 있어요")
        unicode -> UiText.text("Mac에 보낼 글자")
        else -> UiText.text("영문, 숫자, 기호만 보낼 수 있어요")
    }
    fun feedback(value: ReverseScreenTextFeedback): String = when (value.kind) {
        ReverseScreenTextFeedback.Kind.WAITING -> UiText.text("먼저 보낸 내용을 보내는 중이에요")
        ReverseScreenTextFeedback.Kind.SENDING -> UiText.text("보내는 중이에요")
        ReverseScreenTextFeedback.Kind.DELIVERED -> UiText.format("{0}자를 Mac에 전달했어요. 입력됐는지는 Mac 화면에서 확인해 주세요", value.count)
        ReverseScreenTextFeedback.Kind.KEYS -> UiText.format("키를 {0}번 보냈어요", value.count)
        ReverseScreenTextFeedback.Kind.STALE -> UiText.text("화면이 바뀌어 적용되지 않았어요. 글자는 그대로 남겨 뒀어요")
        ReverseScreenTextFeedback.Kind.REMOTE_BUSY -> UiText.text("Mac에서 다른 입력이 진행 중이라 보내지 않았어요")
        ReverseScreenTextFeedback.Kind.CLOSED -> UiText.text("연결이 끊겨 전달됐는지 알 수 없어요. 다시 보내기 전에 Mac 화면을 확인해 주세요")
        ReverseScreenTextFeedback.Kind.REJECTED -> UiText.text("Mac이 이 글자를 받지 않았어요. 글자는 그대로 남겨 뒀어요")
        ReverseScreenTextFeedback.Kind.INVALID -> UiText.text("보낼 수 없는 글자가 섞여 있어요")
        ReverseScreenTextFeedback.Kind.EMPTY -> UiText.text("보낼 글자가 없어요")
        ReverseScreenTextFeedback.Kind.TOO_LONG -> UiText.text("한 번에 보낼 수 있는 길이를 넘었어요. 나눠서 보내 주세요")
        ReverseScreenTextFeedback.Kind.NEEDS_UNICODE -> UiText.text("이 Mac 연결은 한글 등 영문 외 글자를 아직 받을 수 없어요. 글자는 그대로 남겨 뒀어요")
        ReverseScreenTextFeedback.Kind.LOCAL_BUSY -> UiText.text("누르고 있는 버튼이나 터치를 먼저 놓아 주세요")
        ReverseScreenTextFeedback.Kind.UNAVAILABLE -> UiText.text("지금은 입력을 보낼 수 없어요")
    }
    fun controlMenu(control: Boolean) = if (control) UiText.text("보기 전용으로 바꾸기") else UiText.text("조작 허용")
    fun naturalMenu(natural: Boolean) = if (natural) UiText.text("자연 스크롤 끄기") else UiText.text("자연 스크롤 켜기")
    fun padding(system: IntArray, ime: Int) = intArrayOf(system[0], system[1], system[2], maxOf(system[3], ime))
    fun fit(rasterWidth: Int, rasterHeight: Int, areaWidth: Int, areaHeight: Int): Pair<Int, Int>? {
        if (rasterWidth <= 0 || rasterHeight <= 0 || areaWidth <= 0 || areaHeight <= 0) return null
        val scale = minOf(areaWidth.toDouble() / rasterWidth, areaHeight.toDouble() / rasterHeight)
        return (rasterWidth * scale).toInt() to (rasterHeight * scale).toInt()
    }
}

class ReverseScreenViewerActivity : local.androidrelay.companion.LocalizedActivity(), SurfaceHolder.Callback {
    private lateinit var parts: ProductComponents
    private lateinit var ui: ProductTheme
    private lateinit var prefs: SharedPreferences
    private lateinit var video: SurfaceView
    private lateinit var canvas: FrameLayout
    private lateinit var outline: View
    private lateinit var cursor: View
    private lateinit var status: TextView
    private lateinit var detail: TextView
    private lateinit var rotateButton: ProductIconFrame
    private lateinit var menuButton: View
    private lateinit var directButton: TextView
    private lateinit var trackpadButton: TextView
    private lateinit var leftButton: TextView
    private lateinit var rightButton: TextView
    private lateinit var field: ReverseScreenKeyboardField
    private lateinit var sendButton: TextView
    private lateinit var backspaceButton: View
    private lateinit var enterButton: View
    private lateinit var feedback: TextView
    private val composer = ReverseScreenTextComposer()
    private var lastFeedback: ReverseScreenTextFeedback? = null
    private var resumed = false
    private var wantsView = false
    private var stopReturnWatch: (() -> Unit)? = null
    private var viewerID: String? = null
    private var rasterWidth = 0; private var rasterHeight = 0
    private var control = false
    private var inputLost = false
    private val inputControl: Boolean get() = ReverseScreenInputState.usable(control, inputLost)
    private var inputResumed = false
    private var input: ReverseScreenViewerInput? = null
    private var phase = ReverseScreenPhase.CONNECTING
    private var statusText = ReverseScreenChrome.CONNECTING_STATUS
    private var mode = ReverseScreenPointerMode.DIRECT
    private var orientationMode = ReverseScreenOrientation.AUTO
    private var naturalScroll = true
    private var cursorX = ReverseScreenPointerEngine.CENTER; private var cursorY = ReverseScreenPointerEngine.CENTER
    private var shownRightArmed = false
    private val client get() = (application as local.androidrelay.companion.RelayApplication).reverseScreen

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        ui = ProductTheme(this)
        parts = ProductComponents(this, ui)
        prefs = getSharedPreferences("reverse_screen_viewer", Context.MODE_PRIVATE)
        mode = if (prefs.getString("mode", null) == "trackpad") ReverseScreenPointerMode.TRACKPAD else ReverseScreenPointerMode.DIRECT
        orientationMode = ReverseScreenOrientation.from(prefs.getString("orientation", null))
        naturalScroll = prefs.getBoolean("naturalScroll", true)
        prepareWindow()
        val root = parts.column(screen = true)
        root.addView(buildTopBar(), LinearLayout.LayoutParams(-1, -2))
        canvas = object : FrameLayout(this) {
            override fun dispatchTouchEvent(touch: MotionEvent): Boolean {
                if (touch.actionMasked == MotionEvent.ACTION_DOWN && inputControl) parent.requestDisallowInterceptTouchEvent(true)
                return super.dispatchTouchEvent(touch)
            }
        }.apply {
            setBackgroundColor(ProductTheme.BLACK)
            contentDescription = UiText.text("Mac 화면"); isFocusable = true; isFocusableInTouchMode = true
            if (Build.VERSION.SDK_INT >= 26) defaultFocusHighlightEnabled = false
        }
        video = SurfaceView(this).apply { holder.addCallback(this@ReverseScreenViewerActivity) }
        canvas.addView(video, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
        outline = View(this).apply {
            background = GradientDrawable().apply { setColor(Color.TRANSPARENT); setStroke(ui.dp(2), ui.link) }
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        canvas.addView(outline, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
        cursor = View(this).apply {
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(ui.withAlpha(ui.accent, 110)); setStroke(ui.dp(2), ProductTheme.WHITE) }
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO; visibility = View.GONE
        }
        canvas.addView(cursor, FrameLayout.LayoutParams(ui.dp(CURSOR_DP), ui.dp(CURSOR_DP)))
        canvas.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fitRaster() }
        root.addView(canvas, LinearLayout.LayoutParams(-1, ui.dp(ProductTheme.MIN_TARGET_DP), 1f))
        root.addView(buildControls(), LinearLayout.LayoutParams(-1, -2))
        setContentView(object : FrameLayout(this) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val height = MeasureSpec.getSize(heightMeasureSpec) - paddingTop - paddingBottom
                ProductDraftLayout.fit(field, height, 3)
                super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            }
        }.apply {
            addView(ScrollView(context).apply {
                isFillViewport = true
                addView(root, FrameLayout.LayoutParams(-1, -2))
            })
            setOnApplyWindowInsetsListener { view, insets -> applyInsets(view, insets) }
        })
        applyOrientation()
        refreshChrome()
    }

    private fun prepareWindow() {
        window.setBackgroundDrawable(ui.screen())
        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN)
        transparentBars()
        if (Build.VERSION.SDK_INT >= 30) window.setDecorFitsSystemWindows(false) else legacyEdgeToEdge()
        window.attributes = window.attributes.apply { layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES }
    }

    @Suppress("DEPRECATION")
    private fun transparentBars() { window.statusBarColor = Color.TRANSPARENT; window.navigationBarColor = Color.TRANSPARENT }

    @Suppress("DEPRECATION")
    private fun legacyEdgeToEdge() {
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
            View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
    }

    @Suppress("DEPRECATION")
    private fun applyInsets(view: View, insets: WindowInsets): WindowInsets {
        val box = if (Build.VERSION.SDK_INT >= 30) {
            val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            ReverseScreenChrome.padding(intArrayOf(bars.left, bars.top, bars.right, bars.bottom), insets.getInsets(WindowInsets.Type.ime()).bottom)
        } else legacyInsets(insets)
        view.setPadding(box[0], box[1], box[2], box[3])
        return if (Build.VERSION.SDK_INT >= 30) WindowInsets.CONSUMED else insets.consumeSystemWindowInsets()
    }

    @Suppress("DEPRECATION")
    private fun legacyInsets(insets: WindowInsets): IntArray {
        val cut = insets.displayCutout
        return ReverseScreenChrome.padding(intArrayOf(maxOf(insets.systemWindowInsetLeft, cut?.safeInsetLeft ?: 0),
            maxOf(insets.systemWindowInsetTop, cut?.safeInsetTop ?: 0), maxOf(insets.systemWindowInsetRight, cut?.safeInsetRight ?: 0),
            maxOf(insets.systemWindowInsetBottom, cut?.safeInsetBottom ?: 0)), 0)
    }

    private fun paint(view: View, selected: Boolean, enabled: Boolean) = parts.showControl(view, selected, enabled)

    private fun buildTopBar(): View {
        status = parts.body("")
        detail = parts.caption("")
        rotateButton = parts.iconButton("rotate", "", ui.secondary) {
            orient(if (landscape()) ReverseScreenOrientation.PORTRAIT else ReverseScreenOrientation.LANDSCAPE)
        }
        menuButton = parts.iconButton("more", UiText.text("더 보기"), ui.secondary) { showMenu() }
        return parts.controlBar(listOf(rotateButton, menuButton), parts.controlInfo(status, detail)) { finish() }
    }

    private fun buildControls(): View = parts.column().apply {
        setPadding(ui.dp(8), ui.dp(8), ui.dp(8), ui.dp(8))
        setBackgroundColor(ui.surface)
        directButton = parts.controlButton(UiText.text("직접 마우스")) { selectMode(ReverseScreenPointerMode.DIRECT) }
        trackpadButton = parts.controlButton(UiText.text("트랙패드")) { selectMode(ReverseScreenPointerMode.TRACKPAD) }
        leftButton = heldButton(0)
        rightButton = heldButton(1)
        val tight = ui.roomForControls < 360
        if (tight) {
            addView(parts.controlRow(directButton, trackpadButton))
            addView(parts.space(8))
            addView(parts.controlRow(leftButton, rightButton))
        } else addView(parts.controlRow(directButton, trackpadButton, leftButton, rightButton))
        field = ReverseScreenKeyboardField(context) { submitText(it) }.apply {
            parts.styleField(this)
            setHorizontallyScrolling(false)
            maxLines = 3
            ProductDraftLayout.scrollInside(this)
        }
        backspaceButton = parts.controlKey("backspace", UiText.text("Mac에서 한 글자 지우기")) { tapKey('\b') }
        enterButton = parts.controlKey("enter", UiText.text("Mac에 Enter 보내기")) { tapKey('\n') }
        sendButton = parts.controlButton(UiText.text("보내기")) { field.commitNow() }
        addView(parts.space(8))
        if (tight) {
            addView(field)
            addView(parts.space(8))
            addView(parts.controlRow(backspaceButton, enterButton, sendButton))
        } else addView(LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(field, LinearLayout.LayoutParams(0, -2, 1f))
            listOf(backspaceButton, enterButton, sendButton).forEach {
                addView(it, LinearLayout.LayoutParams(-2, -2).apply { marginStart = ui.dp(8) })
            }
        })
        feedback = parts.note("").apply { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
        addView(feedback)
    }

    private fun heldButton(button: Int): TextView = parts.controlButton("") {
        val engine = input?.engine ?: return@controlButton
        if (mode == ReverseScreenPointerMode.DIRECT && button == 1) engine.armRight() else engine.click(button)
        refreshChrome()
    }.apply {
        setOnTouchListener { view, event ->
            val engine = input?.engine
            if (engine == null || (mode == ReverseScreenPointerMode.DIRECT && button == 1)) return@setOnTouchListener false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> view.isPressed = engine.buttonDown(button)
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> { engine.buttonUp(button); view.isPressed = false }
            }
            true
        }
    }

    private fun refreshChrome() {
        status.text = ReverseScreenChrome.connection(phase, statusText, rasterWidth, rasterHeight)
        detail.text = ReverseScreenChrome.detail(inputControl, mode, phase)
        parts.showIcon(rotateButton, "rotate", ProductTrackpadChrome.turn(landscape()), ui.secondary)
        val live = inputControl && phase == ReverseScreenPhase.LIVE
        paint(directButton, inputControl && mode == ReverseScreenPointerMode.DIRECT, inputControl)
        paint(trackpadButton, inputControl && mode == ReverseScreenPointerMode.TRACKPAD, inputControl)
        val armed = input?.engine?.rightArmed == true
        shownRightArmed = armed
        leftButton.text = ReverseScreenChrome.button(mode, 0, false)
        leftButton.contentDescription = ReverseScreenChrome.buttonDescription(mode, 0)
        rightButton.text = ReverseScreenChrome.button(mode, 1, armed)
        rightButton.contentDescription = ReverseScreenChrome.buttonDescription(mode, 1)
        paint(leftButton, false, live); paint(rightButton, armed, live)
        outline.visibility = if (live) View.VISIBLE else View.GONE
        cursor.visibility = if (live && mode == ReverseScreenPointerMode.TRACKPAD) View.VISIBLE else View.GONE
        feedback.text = lastFeedback?.let(ReverseScreenChrome::feedback)
            ?: if (inputLost) UiText.text("지금은 입력을 보낼 수 없어요") else ReverseScreenChrome.help(control, mode)
        feedback.setTextColor(if (lastFeedback?.failed == true) ui.label else ui.secondary)
        refreshText()
        fitRaster()
    }

    private fun refreshText() {
        val open = inputControl && !composer.inFlight
        field.isEnabled = inputControl
        field.hint = ReverseScreenChrome.textHint(inputControl, input?.unicodeSupported == true)
        for (view in listOf(sendButton, backspaceButton, enterButton)) paint(view, false, open && phase == ReverseScreenPhase.LIVE)
    }

    private fun showFeedback(value: ReverseScreenTextFeedback) {
        lastFeedback = value
        feedback.text = ReverseScreenChrome.feedback(value)
        feedback.setTextColor(if (value.failed) ui.label else ui.secondary)
        refreshText()
    }

    private fun selectMode(next: ReverseScreenPointerMode) {
        if (next == mode) return
        mode = next
        input?.engine?.mode = next
        prefs.edit().putString("mode", if (next == ReverseScreenPointerMode.TRACKPAD) "trackpad" else "direct").apply()
        lastFeedback = null
        refreshChrome()
    }

    private fun landscape() = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE

    private fun orient(next: ReverseScreenOrientation) {
        input?.release()
        orientationMode = next
        prefs.edit().putString("orientation", orientationMode.key).apply()
        applyOrientation()
        refreshChrome()
    }

    private fun applyOrientation() {
        requestedOrientation = orientationMode.request
    }

    private fun showMenu() {
        parts.menu(menuButton, *listOfNotNull(
            ReverseScreenChrome.controlMenu(control) to { setControl(!control) },
            UiText.text("다시 연결") to { startViewer() },
            ReverseScreenChrome.naturalMenu(naturalScroll) to { toggleNatural() },
            (UiText.text("자동 회전") to { orient(ReverseScreenOrientation.AUTO) }).takeIf { orientationMode != ReverseScreenOrientation.AUTO },
        ).toTypedArray())
    }

    internal fun chooseControl(value: Boolean) = setControl(value)
    internal val selectedPointerButton: TextView get() = if (mode == ReverseScreenPointerMode.TRACKPAD) trackpadButton else directButton
    internal val accentForTest: Int get() = ui.accent

    private fun setControl(value: Boolean) {
        control = value
        composer.reset(); lastFeedback = null
        startViewer()
        refreshChrome()
    }

    private fun toggleNatural() {
        naturalScroll = !naturalScroll
        prefs.edit().putBoolean("naturalScroll", naturalScroll).apply()
        input?.release()
        input?.engine?.naturalScroll = naturalScroll
        refreshChrome()
    }

    private fun tapKey(value: Char) {
        val current = input
        when {
            current == null || !current.ready -> showFeedback(ReverseScreenTextFeedback.UNAVAILABLE)
            !current.engine.idle -> showFeedback(ReverseScreenTextFeedback.LOCAL_BUSY)
            else -> composer.submit(value.toString(), send = { text, done ->
                if (current.text(text) { disposition -> runOnUiThread { done(disposition) } })
                    ReverseScreenTextResult.PENDING else ReverseScreenTextResult.UNAVAILABLE
            }, cleared = {}, feedback = {
                showFeedback(if (it.kind == ReverseScreenTextFeedback.Kind.DELIVERED) ReverseScreenTextFeedback.keys(1) else it)
            })
        }
    }

    private fun submitText(value: String) {
        val current = input
        composer.submit(value, send = { text, done ->
            current?.send(text) { disposition -> runOnUiThread { done(disposition) } } ?: ReverseScreenTextResult.UNAVAILABLE
        }, cleared = { if (field.text?.toString() == value) field.clearSent() }, feedback = { showFeedback(it) })
    }

    override fun onStart() {
        super.onStart(); resumed = true
        stopReturnWatch = client.watchMacReturn { runOnUiThread { macReturned() } }
        startViewer()
    }
    override fun onResume() { super.onResume(); inputResumed = true; updateInputFocus() }
    override fun onPause() { inputResumed = false; input?.foreground(false); super.onPause() }
    override fun onWindowFocusChanged(hasFocus: Boolean) { super.onWindowFocusChanged(hasFocus); updateInputFocus() }
    private fun updateInputFocus() { input?.foreground(inputResumed && hasWindowFocus()) }
    override fun onStop() {
        resumed = false; wantsView = false; stopReturnWatch?.invoke(); stopReturnWatch = null; stopViewer()
        composer.reset(); field.setText(""); lastFeedback = null
        super.onStop()
    }
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        input?.release()
        refreshChrome()
    }
    override fun surfaceCreated(holder: SurfaceHolder) { if (resumed) startViewer() }
    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit
    override fun surfaceDestroyed(holder: SurfaceHolder) { wantsView = false; stopViewer() }

    private fun startViewer() {
        if (!resumed || !video.holder.surface.isValid) return
        wantsView = true
        stopViewer(); val ticket = UUID.randomUUID().toString(); viewerID = ticket; inputLost = false
        phase = ReverseScreenPhase.CONNECTING; statusText = ReverseScreenChrome.CONNECTING_STATUS
        cursorX = ReverseScreenPointerEngine.CENTER; cursorY = ReverseScreenPointerEngine.CENTER
        if (control) input = ReverseScreenViewerInput(canvas, video, resources.displayMetrics.density,
            send = { draft, sequence, done -> client.sendInput(ticket, draft, sequence, done) },
            failed = { runOnUiThread { if (viewerID == ticket) loseInput() } },
            cursorMoved = { x, y ->
                cursorX = x; cursorY = y
                placeCursor(); if ((input?.engine?.rightArmed == true) != shownRightArmed) refreshChrome() },
            unicode = ReverseScreenUnicodeText.Negotiated { client.supportsText(ticket) }).also {
                it.engine.mode = mode; it.engine.naturalScroll = naturalScroll
            }
        updateInputFocus()
        refreshChrome()
        client.start(ticket, video.holder.surface, viewOnly = !control, status = { text ->
            runOnUiThread { if (resumed && viewerID == ticket) onStatus(text) }
        }, geometry = { width, height ->
            runOnUiThread { if (resumed && viewerID == ticket) { rasterWidth = width; rasterHeight = height; phase = ReverseScreenPhase.LIVE; refreshChrome() } }
        }, presented = { generation -> if (resumed && viewerID == ticket) input?.presented(generation) })
    }

    private fun onStatus(text: String) {
        val next = ReverseScreenChrome.phase(text)
        if (next == ReverseScreenPhase.CONNECTING && phase == ReverseScreenPhase.LIVE) return
        statusText = text; phase = next
        if (next == ReverseScreenPhase.ENDED) {
            stopViewer(); composer.reset()
            if (!ReverseScreenChrome.resumesWhenMacReturns(text)) wantsView = false
        }
        refreshChrome()
    }

    private fun macReturned() {
        if (resumed && wantsView && viewerID == null && phase == ReverseScreenPhase.ENDED) startViewer()
    }

    private fun loseInput() {
        input?.close(); input = null; inputLost = true
        composer.reset(); updateInputFocus(); refreshChrome()
    }

    private fun stopViewer() { input?.close(); input = null; viewerID?.let(client::stop); viewerID = null }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN && inputControl && field.hasFocus() && inside(canvas, event)) {
            getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(field.windowToken, 0)
            canvas.requestFocus()
        }
        return super.dispatchTouchEvent(event)
    }
    private fun inside(view: View, event: MotionEvent): Boolean {
        val origin = IntArray(2).also(view::getLocationOnScreen)
        return event.rawX >= origin[0] && event.rawX < origin[0] + view.width &&
            event.rawY >= origin[1] && event.rawY < origin[1] + view.height
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        if (inputControl && currentFocus !== field && input?.key(event) == true) true else super.dispatchKeyEvent(event)

    private fun fitRaster() {
        val size = ReverseScreenChrome.fit(rasterWidth, rasterHeight, canvas.width, canvas.height) ?: return
        val (width, height) = size
        if (video.layoutParams.width != width || video.layoutParams.height != height) video.layoutParams = FrameLayout.LayoutParams(width, height, Gravity.CENTER)
        val (outlineWidth, outlineHeight) = if (mode == ReverseScreenPointerMode.TRACKPAD) -1 to -1 else width to height
        if (outline.layoutParams.width != outlineWidth || outline.layoutParams.height != outlineHeight)
            outline.layoutParams = FrameLayout.LayoutParams(outlineWidth, outlineHeight, Gravity.CENTER)
        placeCursor()
    }

    private fun placeCursor() {
        val size = ReverseScreenChrome.fit(rasterWidth, rasterHeight, canvas.width, canvas.height) ?: return
        val left = (canvas.width - size.first) / 2f; val top = (canvas.height - size.second) / 2f
        val half = ui.dp(CURSOR_DP) / 2f
        cursor.translationX = left + cursorX / 1_000_000f * (size.first - 1) - half
        cursor.translationY = top + cursorY / 1_000_000f * (size.second - 1) - half
    }

    private companion object {
        const val CURSOR_DP = 20
    }
}

internal object ReverseScreenInputState {
    fun usable(control: Boolean, inputLost: Boolean): Boolean = control && !inputLost
}
