package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.drawable.ColorDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.SeekBar
import local.androidrelay.companion.UiText
import kotlin.math.roundToInt

internal class ProductSeek(context: Context, private val theme: ProductTheme) : SeekBar(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val thumbRadius = theme.dp(THUMB_DP) / 2f
    private val line = theme.dp(LINE_DP).toFloat()

    init {
        max = 100
        background = null
        progressDrawable = ColorDrawable(0)
        thumb = ColorDrawable(0)
        splitTrack = false
        setPadding(thumbRadius.roundToInt(), 0, thumbRadius.roundToInt(), 0)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        setMeasuredDimension(measuredWidth, resolveSize(theme.dp(ProductTheme.MIN_TARGET_DP), heightMeasureSpec))
    }

    override fun onDraw(canvas: Canvas) {
        val middle = height / 2f
        val from = paddingLeft.toFloat()
        val to = (width - paddingRight).toFloat()
        val share = progress / max.toFloat()
        val rtl = layoutDirection == View.LAYOUT_DIRECTION_RTL
        val x = if (rtl) to - (to - from) * share else from + (to - from) * share
        paint.color = theme.track
        canvas.drawRoundRect(0f, middle - line / 2f, width.toFloat(), middle + line / 2f, line / 2f, line / 2f, paint)
        paint.color = theme.label
        canvas.drawRoundRect(if (rtl) x else 0f, middle - line / 2f, if (rtl) width.toFloat() else x, middle + line / 2f, line / 2f, line / 2f, paint)
        canvas.drawCircle(x, middle, thumbRadius, paint)
        if (isFocused) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = theme.dp(ProductTheme.FOCUS_STROKE_DP).toFloat()
            paint.color = theme.focus
            canvas.drawCircle(x, middle, thumbRadius + paint.strokeWidth, paint)
            paint.style = Paint.Style.FILL
        }
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        if (android.os.Build.VERSION.SDK_INT >= 29) systemGestureExclusionRects = listOf(Rect(0, 0, width, height))
    }

    override fun drawableStateChanged() {
        super.drawableStateChanged()
        alpha = if (isEnabled) 1f else ProductTheme.DISABLED
        invalidate()
    }

    companion object {
        const val THUMB_DP = 18
        const val LINE_DP = 4
    }
}

internal class ProductSlider(
    context: Context,
    ui: ProductComponents,
    glyph: String?,
    private val name: String,
) : LinearLayout(context) {
    private val theme = ui.theme
    private val symbol = glyph?.let { ProductGlyphView(context, it, theme.secondary) }
    private val seek = ProductSeek(context, theme)
    private val problem = ui.text("", ProductType.VALUE, theme.secondary).apply { visibility = GONE }
    private var touching = false
    private var symbolButton: View? = null
    var onStart: () -> Unit = {}
    var onChange: (value: Double, finished: Boolean) -> Unit = { _, _ -> }

    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        if (symbol != null) addView(symbol, LayoutParams(theme.dp(GLYPH_DP), theme.dp(GLYPH_DP)).apply { marginEnd = theme.dp(16) })
        addView(seek, LayoutParams(0, theme.dp(ProductTheme.MIN_TARGET_DP), 1f))
        addView(problem, LayoutParams(0, -2, 1f))
        seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(bar: SeekBar, progress: Int, fromUser: Boolean) {
                if (fromUser) onChange(progress / 100.0, !touching)
            }
            override fun onStartTrackingTouch(bar: SeekBar) { touching = true; onStart() }
            override fun onStopTrackingTouch(bar: SeekBar) { touching = false; onChange(bar.progress / 100.0, true) }
        })
    }

    fun onSymbol(label: String, action: () -> Unit) {
        val view = symbol ?: return
        val room = (theme.dp(ProductTheme.MIN_TARGET_DP) - theme.dp(GLYPH_DP)) / 2
        removeView(view)
        val button = FrameLayout(context).apply {
            isFocusable = true
            contentDescription = label
            tooltipText = label
            background = theme.ripple(Color.TRANSPARENT, 24)
            setOnClickListener { action() }
            addView(view, FrameLayout.LayoutParams(theme.dp(GLYPH_DP), theme.dp(GLYPH_DP), Gravity.CENTER))
        }
        symbolButton = button
        addView(button, 0, LayoutParams(theme.dp(GLYPH_DP) + 2 * room, theme.dp(ProductTheme.MIN_TARGET_DP)).apply { marginStart = -room; marginEnd = theme.dp(16) - room })
        clipChildren = false
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        val button = symbolButton ?: return
        val home = parent as? ViewGroup ?: return
        home.touchDelegate = ProductReach(home, { area ->
            area.set(0, 0, button.width, button.height)
            home.offsetDescendantRectToMyCoords(button, area)
        }) { listOf(button) }
    }

    fun show(level: Double?, ready: Boolean, reason: String?, unavailable: String? = null) {
        val cannot = unavailable != null && level == null
        seek.visibility = if (cannot) GONE else VISIBLE
        problem.visibility = if (cannot) VISIBLE else GONE
        if (cannot) {
            if (problem.text.toString() != unavailable) problem.text = unavailable
            contentDescription = "$name, $unavailable"
            return
        }
        val percent = level?.let { (it * 100).roundToInt().coerceIn(0, 100) }
        if (!touching && percent != null && seek.progress != percent) seek.progress = percent
        seek.isEnabled = ready
        symbol?.alpha = if (ready) 1f else ProductTheme.DISABLED
        val words = name + ", " + if (ready) "$percent%" else reason ?: UiText.text("확인 중")
        if (contentDescription != words) contentDescription = words
        if (seek.contentDescription != name) seek.contentDescription = name
    }

    private companion object { const val GLYPH_DP = 21 }
}
