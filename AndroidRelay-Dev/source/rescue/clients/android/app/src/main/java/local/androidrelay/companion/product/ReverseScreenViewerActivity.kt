package local.androidrelay.companion.product

import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.text.TextUtils
import android.util.TypedValue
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
import android.widget.PopupMenu
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.relay.ReverseScreenStatus
import java.util.UUID

internal enum class ReverseScreenPhase { CONNECTING, LIVE, ENDED }

internal enum class ReverseScreenOrientation(val key: String) {
    AUTO("auto"), PORTRAIT("portrait"), LANDSCAPE("landscape");
    fun next() = values()[(ordinal + 1) % values().size]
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
        mode == ReverseScreenPointerMode.DIRECT -> UiText.text("탭은 클릭, 끌면 드래그, 두 손가락은 스크롤")
        else -> UiText.text("한 손가락 이동, 탭은 클릭, 두 손가락 탭은 오른쪽 클릭, 두 손가락 스크롤")
    }
    fun orientation(value: ReverseScreenOrientation): String = when (value) {
        ReverseScreenOrientation.AUTO -> UiText.text("회전 자동")
        ReverseScreenOrientation.PORTRAIT -> UiText.text("회전 세로")
        ReverseScreenOrientation.LANDSCAPE -> UiText.text("회전 가로")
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
        ReverseScreenTextFeedback.Kind.WAITING -> UiText.text("앞선 글자를 보내는 중이에요")
        ReverseScreenTextFeedback.Kind.SENDING -> UiText.text("보내는 중이에요")
        ReverseScreenTextFeedback.Kind.DELIVERED -> UiText.format("글자 {0}개를 Mac에 전달했어요. 입력됐는지는 Mac 화면에서 확인해 주세요", value.count)
        ReverseScreenTextFeedback.Kind.KEYS -> UiText.format("키 입력 {0}개를 보냈어요", value.count)
        ReverseScreenTextFeedback.Kind.STALE -> UiText.text("화면이 바뀌어 적용되지 않았어요. 글자는 그대로 남겨 뒀어요")
        ReverseScreenTextFeedback.Kind.REMOTE_BUSY -> UiText.text("Mac에서 다른 입력이 진행 중이라 보내지 않았어요")
        ReverseScreenTextFeedback.Kind.CLOSED -> UiText.text("연결이 끊겨 전달됐는지 알 수 없어요. 다시 보내기 전에 Mac 화면을 확인해 주세요")
        ReverseScreenTextFeedback.Kind.REJECTED -> UiText.text("Mac이 이 글자를 받지 않았어요. 글자는 그대로 남겨 뒀어요")
        ReverseScreenTextFeedback.Kind.INVALID -> UiText.text("보낼 수 없는 문자가 섞여 있어요")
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
    override val darkSurface: Boolean get() = true
    private lateinit var ui: ProductTheme
    private lateinit var prefs: SharedPreferences
    private lateinit var video: SurfaceView
    private lateinit var canvas: FrameLayout
    private lateinit var outline: View
    private lateinit var cursor: View
    private lateinit var status: TextView
    private lateinit var detail: TextView
    private lateinit var rotateButton: TextView
    private lateinit var menuButton: TextView
    private lateinit var directButton: TextView
    private lateinit var trackpadButton: TextView
    private lateinit var leftButton: TextView
    private lateinit var rightButton: TextView
    private lateinit var field: ReverseScreenKeyboardField
    private lateinit var sendButton: TextView
    private lateinit var backspaceButton: TextView
    private lateinit var enterButton: TextView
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
        prefs = getSharedPreferences("reverse_screen_viewer", Context.MODE_PRIVATE)
        mode = if (prefs.getString("mode", null) == "trackpad") ReverseScreenPointerMode.TRACKPAD else ReverseScreenPointerMode.DIRECT
        orientationMode = ReverseScreenOrientation.from(prefs.getString("orientation", null))
        naturalScroll = prefs.getBoolean("naturalScroll", true)
        prepareWindow()
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setBackgroundColor(Color.BLACK) }
        root.addView(buildTopBar(), LinearLayout.LayoutParams(-1, -2))
        canvas = FrameLayout(this).apply {
            contentDescription = UiText.text("Mac 화면"); isFocusable = true; isFocusableInTouchMode = true
            if (Build.VERSION.SDK_INT >= 26) defaultFocusHighlightEnabled = false
        }
        video = SurfaceView(this).apply { holder.addCallback(this@ReverseScreenViewerActivity) }
        canvas.addView(video, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
        outline = View(this).apply {
            background = GradientDrawable().apply { setColor(Color.TRANSPARENT); setStroke(ui.dp(2), ui.accent) }
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        canvas.addView(outline, FrameLayout.LayoutParams(-1, -1, Gravity.CENTER))
        cursor = View(this).apply {
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(ui.withAlpha(ui.accent, 110)); setStroke(ui.dp(2), Color.WHITE) }
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO; visibility = View.GONE
        }
        canvas.addView(cursor, FrameLayout.LayoutParams(ui.dp(CURSOR_DP), ui.dp(CURSOR_DP)))
        canvas.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fitRaster() }
        root.addView(canvas, LinearLayout.LayoutParams(-1, 0, 1f))
        root.addView(buildControls(), LinearLayout.LayoutParams(-1, -2))
        root.setOnApplyWindowInsetsListener { view, insets -> applyInsets(view, insets) }
        setContentView(root)
        applyOrientation()
        refreshChrome()
    }

    private fun prepareWindow() {
        window.setBackgroundDrawable(ColorDrawable(Color.BLACK))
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


    private fun label(size: Float, color: Int) = TextView(this).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size); setTextColor(color); maxLines = 1; ellipsize = TextUtils.TruncateAt.END
    }

    private fun pill(text: String, action: () -> Unit): TextView = TextView(this).apply {
        this.text = text; gravity = Gravity.CENTER; maxLines = 2
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f); setTextColor(ui.label)
        minHeight = ui.dp(48); minimumHeight = ui.dp(48); minWidth = ui.dp(48); minimumWidth = ui.dp(48)
        setPadding(ui.dp(10), 0, ui.dp(10), 0)
        background = ui.ripple(ui.accentSoft, 24)
        isClickable = true; isFocusable = true
        setOnClickListener { action() }
    }

    private fun circle(glyph: String, description: String, action: () -> Unit) = pill(glyph, action).apply {
        setPadding(0, 0, 0, 0); setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f); contentDescription = description
    }

    private fun square() = LinearLayout.LayoutParams(ui.dp(48), ui.dp(48))

    private fun row(vararg views: View) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        views.forEach { addView(it, LinearLayout.LayoutParams(0, -2, 1f).apply { setMargins(ui.dp(3), 0, ui.dp(3), 0) }) }
    }

    private fun paint(view: TextView, selected: Boolean, enabled: Boolean) {
        view.isSelected = selected; view.isEnabled = enabled; view.alpha = if (enabled) 1f else .45f
        view.background = ui.ripple(if (selected) ui.accent else ui.accentSoft, 24)
        view.setTextColor(ProductAccent.choiceTextColor(selected, ui.accent, ui.label))
    }

    private fun buildTopBar(): View = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        setPadding(ui.dp(8), ui.dp(4), ui.dp(8), ui.dp(4)); background = ColorDrawable(ui.solid)
        addView(circle("✕", UiText.text("닫기")) { finish() }, square())
        val info = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; setPadding(ui.dp(8), 0, ui.dp(8), 0) }
        status = label(14f, ui.label).apply { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
        detail = label(12f, ui.secondary)
        info.addView(status); info.addView(detail)
        addView(info, LinearLayout.LayoutParams(0, -2, 1f))
        rotateButton = pill("") { cycleOrientation() }
        addView(rotateButton, LinearLayout.LayoutParams(-2, ui.dp(48)))
        menuButton = circle("⋯", UiText.text("더 보기")) { showMenu() }
        addView(menuButton, square().apply { marginStart = ui.dp(6) })
    }

    private fun buildControls(): View = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(ui.dp(5), ui.dp(6), ui.dp(5), ui.dp(4)); background = ColorDrawable(ui.solid)
        directButton = pill(UiText.text("직접 마우스")) { selectMode(ReverseScreenPointerMode.DIRECT) }
        trackpadButton = pill(UiText.text("트랙패드")) { selectMode(ReverseScreenPointerMode.TRACKPAD) }
        leftButton = heldButton(0); rightButton = heldButton(1)
        addView(row(directButton, trackpadButton, leftButton, rightButton))
        field = ReverseScreenKeyboardField(context) { submitText(it) }.apply {
            setTextColor(ui.label); setHintTextColor(ui.secondary); setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
            minHeight = ui.dp(48); background = ui.rounded(ui.accentSoft, 12); setPadding(ui.dp(12), 0, ui.dp(12), 0)
        }
        backspaceButton = circle("⌫", UiText.text("Mac에서 한 글자 지우기")) { tapKey('\b') }
        enterButton = circle("↵", UiText.text("Mac에 Enter 보내기")) { tapKey('\n') }
        sendButton = pill(UiText.text("보내기")) { field.commitNow() }
        val keys = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        keys.addView(field, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = ui.dp(3) })
        keys.addView(backspaceButton, square().apply { marginStart = ui.dp(6) })
        keys.addView(enterButton, square().apply { marginStart = ui.dp(6) })
        keys.addView(sendButton, LinearLayout.LayoutParams(-2, ui.dp(48)).apply { marginStart = ui.dp(6); marginEnd = ui.dp(3) })
        addView(keys, LinearLayout.LayoutParams(-1, -2).apply { topMargin = ui.dp(6) })
        feedback = label(12f, ui.secondary).apply {
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE; setPadding(ui.dp(6), ui.dp(4), ui.dp(6), 0)
        }
        addView(feedback)
    }

    private fun heldButton(button: Int): TextView = pill("") {
        val engine = input?.engine ?: return@pill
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
        rotateButton.text = ReverseScreenChrome.orientation(orientationMode)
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

    private fun cycleOrientation() {
        input?.release()
        orientationMode = orientationMode.next()
        prefs.edit().putString("orientation", orientationMode.key).apply()
        applyOrientation()
        refreshChrome()
    }

    private fun applyOrientation() {
        requestedOrientation = when (orientationMode) {
            ReverseScreenOrientation.PORTRAIT -> ActivityInfo.SCREEN_ORIENTATION_USER_PORTRAIT
            ReverseScreenOrientation.LANDSCAPE -> ActivityInfo.SCREEN_ORIENTATION_USER_LANDSCAPE
            ReverseScreenOrientation.AUTO -> ActivityInfo.SCREEN_ORIENTATION_FULL_USER
        }
    }

    private fun showMenu() {
        PopupMenu(this, menuButton).apply {
            menu.add(0, MENU_CONTROL, 0, ReverseScreenChrome.controlMenu(control))
            menu.add(0, MENU_RECONNECT, 1, UiText.text("다시 연결"))
            menu.add(0, MENU_NATURAL, 2, ReverseScreenChrome.naturalMenu(naturalScroll))
            setOnMenuItemClickListener { item ->
                when (item.itemId) {
                    MENU_CONTROL -> setControl(!control)
                    MENU_RECONNECT -> startViewer()
                    MENU_NATURAL -> toggleNatural()
                }
                true
            }
        }.show()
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
        const val CURSOR_DP = 18
        const val MENU_CONTROL = 1
        const val MENU_RECONNECT = 2
        const val MENU_NATURAL = 3
    }
}

internal object ReverseScreenInputState {
    fun usable(control: Boolean, inputLost: Boolean): Boolean = control && !inputLost
}
