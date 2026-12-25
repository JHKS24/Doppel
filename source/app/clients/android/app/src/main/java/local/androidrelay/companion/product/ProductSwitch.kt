package local.androidrelay.companion.product

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.view.animation.PathInterpolator
import android.widget.CompoundButton

internal object ProductSwitchLook {
    data class Look(val track: Int, val knob: Int, val alpha: Float)

    fun of(checked: Boolean, enabled: Boolean, accent: Int, off: Int, knob: Int, knobOff: Int) =
        Look(if (checked) accent else off, if (checked) knob else knobOff, if (enabled) 1f else ProductTheme.DISABLED)
}

internal object ProductToggleGeometry {
    const val TRACK_WIDTH = 44
    const val TRACK_HEIGHT = 26
    const val KNOB = 20
    const val SIDE = 8
    val width = TRACK_WIDTH + SIDE * 2
    val height = maxOf(ProductTheme.MIN_TARGET_DP, TRACK_HEIGHT + ProductTheme.FOCUS_STROKE_DP * 2)
}

internal class ProductToggle(context: Context, private val theme: ProductTheme) : CompoundButton(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val track = RectF()
    private var place = 0f
    private var move: ValueAnimator? = null

    init {
        buttonDrawable = null
        background = null
        minimumWidth = theme.dp(ProductToggleGeometry.width)
        minimumHeight = theme.dp(ProductToggleGeometry.height)
        isClickable = true
        isFocusable = true
        defaultFocusHighlightEnabled = false
    }

    override fun setChecked(checked: Boolean) {
        val changed = checked != isChecked
        super.setChecked(checked)
        val target = if (isChecked) 1f else 0f
        move?.cancel()
        if (!changed || !isLaidOut || !isShown) { place = target; invalidate(); return }
        move = ValueAnimator.ofFloat(place, target).apply {
            duration = MOVE_MS
            interpolator = PathInterpolator(.2f, .8f, .2f, 1f)
            addUpdateListener { place = it.animatedValue as Float; invalidate() }
            start()
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension(theme.dp(ProductToggleGeometry.width), theme.dp(ProductToggleGeometry.height))
    }

    override fun onDraw(canvas: Canvas) {
        val wide = theme.dp(ProductToggleGeometry.TRACK_WIDTH).toFloat()
        val high = theme.dp(ProductToggleGeometry.TRACK_HEIGHT).toFloat()
        val left = (width - wide) / 2f
        val top = (height - high) / 2f
        track.set(left, top, left + wide, top + high)
        if (isFocused) {
            val ring = theme.dp(ProductTheme.FOCUS_STROKE_DP).toFloat()
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = ring
            paint.color = theme.focus
            track.inset(-ring, -ring)
            canvas.drawRoundRect(track, track.height() / 2f, track.height() / 2f, paint)
            track.inset(ring, ring)
        }
        val look = ProductSwitchLook.of(isChecked, isEnabled, theme.accent, theme.off, theme.knob, theme.knobOff)
        paint.style = Paint.Style.FILL
        paint.color = look.track
        paint.alpha = (255 * look.alpha).toInt()
        canvas.drawRoundRect(track, high / 2f, high / 2f, paint)
        paint.color = look.knob
        paint.alpha = (255 * look.alpha).toInt()
        val start = left + high / 2f
        canvas.drawCircle(start + (wide - high) * place, height / 2f, theme.dp(ProductToggleGeometry.KNOB) / 2f, paint)
    }

    override fun drawableStateChanged() { super.drawableStateChanged(); invalidate() }
    override fun getAccessibilityClassName() = "android.widget.Switch"

    private companion object { const val MOVE_MS = 180L }
}
