package local.androidrelay.companion.product

import android.content.res.ColorStateList
import android.widget.SeekBar

internal object ProductSliderColors {
    data class Colors(val fill: Int, val disabledFill: Int, val track: Int)

    const val TRACK_ALPHA = 140

    fun of(accent: Int, secondary: Int): Colors =
        Colors(fill = accent, disabledFill = secondary, track = (secondary and 0x00FFFFFF) or (TRACK_ALPHA shl 24))

    fun apply(seek: SeekBar, theme: ProductTheme) {
        val colors = of(theme.accent, theme.secondary)
        val states = arrayOf(intArrayOf(android.R.attr.state_enabled), intArrayOf())
        val fill = ColorStateList(states, intArrayOf(colors.fill, colors.disabledFill))
        seek.progressTintList = fill
        seek.thumbTintList = fill
        seek.progressBackgroundTintList = ColorStateList.valueOf(colors.track)
        seek.alpha = 1f
    }
}
