package local.androidrelay.companion.product

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Outline
import android.view.Gravity
import android.view.View
import android.view.ViewOutlineProvider
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText
import kotlin.math.roundToInt

internal class ProductMacStage(activity: Activity, private val ui: ProductBasicParts) : FrameLayout(activity) {
    private val theme = ui.theme
    private val picture = ProductMacPicture(activity, theme, ProductMacPicture.Look.STAGE)
    private val shade = ProductMacShade(activity, theme)
    private val cable = ProductMacCable(activity, theme)
    private val asleep = FrameLayout(activity).apply { setBackgroundColor(MacPalette.ASLEEP) }
    private val words = ui.text("", ProductType.CAPTION, MacPalette.ASLEEP_WORDS).apply { gravity = Gravity.CENTER }
    private val button = ui.text("", ProductType.VALUE, MacPalette.BUTTON_WORDS, strong = true).apply {
        gravity = Gravity.CENTER
        isFocusable = true
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        background = theme.inset(theme.ripple(MacPalette.BUTTON, 10), 2)
        setPadding(theme.dp(22), theme.dp(8), theme.dp(22), theme.dp(8))
        accessibilityDelegate = object : AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.Button"
            }
        }
    }
    private val locked = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER
        setBackgroundColor(MacPalette.VEIL)
        addView(ProductGlyphView(activity, "lock", MacPalette.ON_VEIL), LinearLayout.LayoutParams(theme.dp(30), theme.dp(30)))
        addView(ui.text(UiText.text("잠겼어요"), ProductType.CAPTION, MacPalette.ON_VEIL), LinearLayout.LayoutParams(-2, -2).apply { topMargin = theme.dp(6) })
    }
    private val here = ProductMacHere(activity, ui)
    private val landed = ImageView(activity).apply {
        scaleType = ImageView.ScaleType.CENTER_CROP
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val glass = FrameLayout(activity).apply {
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) = outline.setRoundRect(0, 0, view.width, view.height, theme.dp(7).toFloat())
        }
        addView(shade, LayoutParams(-1, -1))
        listOf(locked, asleep, here, landed).forEach { addView(it.apply { visibility = GONE }, LayoutParams(-1, -1)) }
    }
    private val body = ProductMacBody(activity, theme)
    private val waves = ProductMacWaves(activity, theme)
    private val hush = ProductMacHush(activity, ui)
    private val ring = ProductMacRing(this, body, here, waves)
    private var wake: Pair<String, () -> Unit>? = null
    private var stop: (() -> Unit)? = null
    private var closed = false
    private var held = false

    init {
        asleep.addView(words, LayoutParams(-1, -2, Gravity.CENTER))
        asleep.addView(button, LayoutParams(-2, -2, Gravity.CENTER))
        val look = ProductMacPicture.Look.STAGE
        val place = picture.over(theme.px(1f))
        fun size(value: Float) = theme.px(value).roundToInt()
        clipChildren = false
        body.addView(picture)
        body.addView(glass, LayoutParams(place.width(), place.height()).apply { leftMargin = place.left; topMargin = place.top })
        addView(cable, LayoutParams(-1, -1))
        addView(waves, LayoutParams(-1, -1))
        addView(body, LayoutParams(-1, -1))
        addView(hush, LayoutParams(-2, -2, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        picture.turned = ::turned
        layoutParams = LinearLayout.LayoutParams(size(look.width), size(look.height)).apply { gravity = Gravity.CENTER_HORIZONTAL; topMargin = theme.dp(4) }
    }

    val kind: MacKind get() = picture.kind
    val level: Float get() = shade.level
    val sleeping: Boolean get() = asleep.tag == true
    val shut: Float get() = picture.shut
    val paper: Bitmap? get() = picture.paper
    val plugged: ProductMacCable.Power get() = cable.power

    fun show(kind: MacKind) {
        picture.kind = kind
        refold()
    }

    fun power(battery: MacBatteryState?) = cable.show(ProductMacCable.Power.of(battery, kind))

    fun front(on: Boolean) {
        cable.front(on)
        ring.front(on)
    }

    fun wear(paper: Bitmap?, smooth: Boolean) = picture.wear(paper, smooth)

    fun lid(closed: Boolean) {
        if (this.closed == closed) return
        this.closed = closed
        refold()
    }

    fun hold() {
        held = true
        clear()
        picture.jump(0f)
    }

    fun free() {
        held = false
        refold()
    }

    fun light(level: Double?, smooth: Boolean = true) {
        shade.light(level?.toFloat() ?: 1f, if (smooth) LIGHT_MS else 0)
        skin()
    }

    fun awake() {
        wake = null
        fade(asleep, false)
        skin()
        act()
    }

    fun sleep(line: String) {
        put(words, line)
        words.visibility = VISIBLE
        button.visibility = GONE
        wake = null
        fade(asleep, true)
        skin()
        act()
    }

    fun sleep(action: String, run: () -> Unit) {
        put(button, action)
        button.setOnClickListener { run() }
        words.visibility = GONE
        button.visibility = VISIBLE
        wake = action to run
        fade(asleep, true)
        skin()
        act()
    }

    fun lock(on: Boolean) = fade(locked, on)

    fun ring(stop: (() -> Unit)?) {
        this.stop = stop
        fade(here, stop != null)
        ring.on(stop != null)
        setOnClickListener(stop?.let { run -> OnClickListener { run() } })
        isClickable = stop != null
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        skin()
        act()
    }

    fun land(photo: Bitmap?, hold: Long, fade: Long) {
        if (photo == null || !ProductMotion.on) return
        landed.animate().cancel()
        landed.setImageBitmap(photo)
        landed.alpha = 1f
        landed.visibility = VISIBLE
        landed.animate().alpha(0f).setStartDelay(hold).setDuration(fade).withEndAction { clear(); refold() }.start()
    }

    fun clear() {
        landed.animate().cancel()
        landed.visibility = GONE
        landed.setImageDrawable(null)
    }

    private fun refold() {
        if (!held && landed.visibility != VISIBLE) picture.fold(closed)
        act()
    }

    private fun turned(shut: Float) {
        val open = shut == 0f
        if (open && glass.visibility != VISIBLE) here.appear()
        glass.visibility = if (open) VISIBLE else INVISIBLE
        cable.look(shut)
    }

    private fun skin() {
        picture.tint = if (stop != null) theme.accent else 0
        picture.lit = if (stop != null) 1f else if (sleeping) 0f else 1f - ProductMacLight.shade(level)
        picture.rim = if (stop != null || sleeping) 0f else ProductMacLight.rim(level)
    }

    private fun act() {
        val shut = closed && kind == MacKind.LAPTOP
        val ringing = stop
        val waking = wake
        when {
            ringing != null -> hush.show(UiText.text("소리 끄기"), shut, ringing)
            waking != null && shut -> hush.show(waking.first, true, waking.second)
            else -> hush.hide()
        }
        waves.low(shut)
    }

    private fun put(view: TextView, value: String) { if (view.text.toString() != value) view.text = value }

    private fun fade(view: View, on: Boolean) {
        if (view.tag == on) return
        val first = view.tag == null
        view.tag = on
        view.animate().cancel()
        if (first || !isLaidOut || !ProductMotion.on) {
            view.alpha = 1f
            view.visibility = if (on) VISIBLE else GONE
            return
        }
        if (on && view.visibility != VISIBLE) { view.alpha = 0f; view.visibility = VISIBLE }
        view.animate().alpha(if (on) 1f else 0f).setDuration(ProductMotion.SHORT_MS)
            .withEndAction { if (view.tag == false) view.visibility = GONE }.start()
    }

    companion object {
        private const val LIGHT_MS = 200L
    }
}
