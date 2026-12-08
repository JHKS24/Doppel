package local.androidrelay.companion.product

import android.app.Activity
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.LayerDrawable
import android.graphics.drawable.RippleDrawable
import android.graphics.drawable.StateListDrawable

internal class ProductTheme(
    private val activity: Activity,
    accentOverride: Int? = null,
) {
    val compact = activity.resources.configuration.screenWidthDp < 400
    val gutter = if (compact) 16 else 24
    val dark = activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
        Configuration.UI_MODE_NIGHT_YES
    val background = color(if (dark) "#151618" else "#F3F4F6")
    val glass = color(if (dark) "#D9252629" else "#C2FFFFFF")
    val solid = color(if (dark) "#E81B2028" else "#EFFFFFFF")
    val border = color(if (dark) "#663B4656" else "#E6FFFFFF")
    val label = color(if (dark) "#F5F7FA" else "#171B22")
    val secondary = color(if (dark) "#AEB7C5" else "#5F6268")
    val accent = accentOverride ?: ProductAccent.color(activity, dark)
    val onAccent = ProductAccent.onAccent(accent)
    val onAccentText = ProductAccent.onAccentText(accent)
    val accentSoft = color(if (dark) "#303744" else "#E8EEF8").let { base ->
        if (accentOverride == null && ProductAccent.current(activity) == AccentPreset.BLUE) base else ProductAccent.blend(base, accent, 0.14f)
    }
    val success = color(if (dark) "#57D392" else "#16794A")
    val divider = color(if (dark) "#3A4350" else "#D9E1EC")
    val danger = color(if (dark) "#FF8A80" else "#D92D20")
    val focus = accent

    fun dp(value: Int) = (value * activity.resources.displayMetrics.density).toInt()

    fun screen() = ColorDrawable(background)

    fun glass(radius: Int = 28) = GradientDrawable().apply {
        setColor(glass)
        cornerRadius = dp(radius).toFloat()
        setStroke(dp(1).coerceAtLeast(1), border)
    }

    fun rounded(fill: Int, radius: Int, stroke: Int? = null) = GradientDrawable().apply {
        setColor(fill)
        cornerRadius = dp(radius).toFloat()
        stroke?.let { setStroke(dp(1).coerceAtLeast(1), it) }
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

    fun ripple(fill: Int, radius: Int, stroke: Int? = border) = RippleDrawable(
        ColorStateList.valueOf(withAlpha(accent, 40)),
        focusable(fill, radius, stroke),
        null,
    )

    fun actionColors(enabled: Int) = ColorStateList(
        arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf()),
        intArrayOf(withAlpha(secondary, 150), enabled),
    )

    fun checkedColors(off: Int) = ColorStateList(
        arrayOf(intArrayOf(-android.R.attr.state_enabled), intArrayOf(android.R.attr.state_checked), intArrayOf()),
        intArrayOf(withAlpha(secondary, 90), accent, off),
    )

    fun withAlpha(value: Int, alpha: Int) =
        Color.argb(alpha, Color.red(value), Color.green(value), Color.blue(value))

    private fun color(value: String) = Color.parseColor(value)

    companion object {
        const val MIN_TARGET_DP = 48
        const val FOCUS_STROKE_DP = 2
    }
}
