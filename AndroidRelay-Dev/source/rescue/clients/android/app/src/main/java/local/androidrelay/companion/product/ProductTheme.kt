package local.androidrelay.companion.product

import android.app.Activity
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.InsetDrawable
import android.graphics.drawable.LayerDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable
import local.androidrelay.companion.R
import kotlin.math.roundToInt

internal object ProductType {
    const val FIGURE = 52f
    const val DIGITS = 32f
    const val PAGE = 30f
    const val SHEET = 22f
    const val NAME = 21f
    const val BODY = 17f
    const val VALUE = 15f
    const val CAPTION = 13f
    const val STRONG = 600
    const val LIGHT = 300
    const val LINE = 1.15f

    private val plain: Typeface by lazy { Typeface.create("sans-serif", Typeface.NORMAL) }
    private val strong: Typeface by lazy { Typeface.create(plain, STRONG, false) }
    private val light: Typeface by lazy { Typeface.create(plain, LIGHT, false) }

    fun face(strong: Boolean): Typeface = if (strong) this.strong else plain

    fun face(size: Float, strong: Boolean): Typeface = if (size == FIGURE) light else face(strong)

    fun tracking(size: Float): Float = when (size) {
        FIGURE -> -0.045f
        PAGE -> -0.03f
        SHEET -> -0.025f
        NAME -> -0.02f
        BODY, VALUE -> -0.01f
        else -> 0f
    }
}

internal class ProductPlayerLook(val dark: Boolean, val ground: Int, val words: Int, val track: Int, val hint: Int, val mark: Int) {
    companion object {
        val DARK = ProductPlayerLook(true, 0xFF141518.toInt(), 0xFFC3C6CD.toInt(), 0x38FFFFFF, 0xBD0A0B0D.toInt(), 0xFF141518.toInt())

        fun light(ground: Int, words: Int, mark: Int) = ProductPlayerLook(false, ground, words, 0x24141517, 0xE6FFFFFF.toInt(), mark)
    }
}

internal class ProductTheme(private val activity: Activity) {
    val roomForControls get() = activity.resources.configuration.run { screenWidthDp / fontScale.coerceAtLeast(1f) }
    val gutter = GUTTER
    val dark = activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
        Configuration.UI_MODE_NIGHT_YES
    val background = activity.getColor(R.color.product_background)
    val surface = activity.getColor(R.color.product_surface)
    val label = activity.getColor(R.color.product_label)
    val secondary = activity.getColor(R.color.product_secondary)
    val border = activity.getColor(R.color.product_line)
    val off = activity.getColor(R.color.product_off)
    val knob = activity.getColor(R.color.product_knob)
    val knobOff = activity.getColor(R.color.product_knob_off)
    val warning = activity.getColor(R.color.product_warning)
    val danger = activity.getColor(R.color.product_danger)
    val tile = activity.getColor(R.color.product_tile)
    val track = activity.getColor(R.color.product_track)
    val segment = activity.getColor(R.color.product_segment)
    val raised = if (dark) track else tile
    val strong = activity.getColor(R.color.product_strong)
    val onStrong = activity.getColor(R.color.product_on_strong)
    private val preset = ProductAccent.current(activity)
    val accent = preset.fill
    val onAccent = ProductAccent.ON_FILL
    val link = preset.link(dark)
    val pick = ProductAccent.pick(surface, preset, dark)
    val focus = link
    val player = if (dark) ProductPlayerLook.DARK else ProductPlayerLook.light(background, secondary, onStrong)

    fun dp(value: Int) = (value * activity.resources.displayMetrics.density).roundToInt()

    fun px(value: Float) = value * activity.resources.displayMetrics.density

    fun screen() = ColorDrawable(background)

    fun rounded(fill: Int, radius: Int, stroke: Int? = null) = GradientDrawable().apply {
        setColor(fill)
        cornerRadius = dp(radius).toFloat()
        stroke?.let { setStroke(dp(1).coerceAtLeast(1), it) }
    }

    fun roundedTop(fill: Int, radius: Int) = GradientDrawable().apply {
        setColor(fill)
        val corner = dp(radius).toFloat()
        cornerRadii = floatArrayOf(corner, corner, corner, corner, 0f, 0f, 0f, 0f)
    }

    fun circle(fill: Int, stroke: Int? = null, width: Float = 1.5f) = GradientDrawable().apply {
        shape = GradientDrawable.OVAL
        setColor(fill)
        stroke?.let { setStroke(px(width).roundToInt().coerceAtLeast(1), it) }
    }

    fun underline(height: Int = 2): Drawable = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_focused), line(label, height))
        addState(intArrayOf(), line(off, height))
    }

    fun line(color: Int, height: Int): Drawable = LayerDrawable(arrayOf<Drawable>(ColorDrawable(color))).apply {
        setLayerHeight(0, dp(height))
        setLayerGravity(0, android.view.Gravity.BOTTOM or android.view.Gravity.FILL_HORIZONTAL)
    }

    fun focusRing(radius: Int) = GradientDrawable().apply {
        setColor(Color.TRANSPARENT)
        cornerRadius = dp(radius).toFloat()
        setStroke(dp(FOCUS_STROKE_DP).coerceAtLeast(2), focus)
    }

    fun focusable(fill: Int, radius: Int, stroke: Int? = null) = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_focused), LayerDrawable(arrayOf<Drawable>(rounded(fill, radius, stroke), focusRing(radius))))
        addState(intArrayOf(), rounded(fill, radius, stroke))
    }

    fun ripple(fill: Int, radius: Int, stroke: Int? = null) = RippleDrawable(
        ColorStateList.valueOf(withAlpha(if (fill == strong) onStrong else label, 30)),
        focusable(fill, radius, stroke),
        rounded(Color.WHITE, radius),
    )

    fun rowRipple(fill: Int = Color.TRANSPARENT) = ripple(fill, 0)

    fun inset(drawable: Drawable, vertical: Int) = InsetDrawable(drawable, 0, dp(vertical), 0, dp(vertical))

    fun divider(start: Int, end: Int = 0): Drawable = object : InsetDrawable(ColorDrawable(border), dp(start), 0, dp(end), 0) {
        override fun getIntrinsicHeight() = dp(1).coerceAtLeast(1)
    }

    fun actionColors(enabled: Int, disabled: Int = withAlpha(enabled, DISABLED_ALPHA)) = ColorStateList(
        arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
        intArrayOf(disabled, enabled),
    )

    fun withAlpha(value: Int, alpha: Int) =
        Color.argb(alpha, Color.red(value), Color.green(value), Color.blue(value))

    companion object {
        const val MIN_TARGET_DP = 48
        const val GUTTER = 16
        const val PAGE_WIDTH = 640
        const val SHEET_WIDTH = 560
        const val DISABLED = .38f
        const val DISABLED_ALPHA = 97
        const val LIGHT_LABEL = 0xFF141517.toInt()
        const val DARK_LABEL = 0xFFF3F3F4.toInt()
        const val DARK_SECONDARY = 0xFFA2A4AA.toInt()
        const val LIGHT_DANGER = 0xFFD92D20.toInt()
        const val DARK_DANGER = 0xFFFF8A80.toInt()
        const val GUARD_TRACK = 0xFF62656C.toInt()
        const val ICON_FALLBACK = 0xFF85858A.toInt()
        const val WHITE = Color.WHITE
        const val BLACK = Color.BLACK
        const val FOCUS_STROKE_DP = 2
    }
}
