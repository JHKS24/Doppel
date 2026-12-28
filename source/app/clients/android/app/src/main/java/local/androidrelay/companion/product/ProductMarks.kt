package local.androidrelay.companion.product

import android.animation.ValueAnimator
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.drawable.InsetDrawable
import android.view.Gravity
import android.view.View
import android.view.ViewOutlineProvider
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.CompoundButton
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.send.SentPhotos
import kotlin.math.roundToInt

internal class ProductProgress(context: Context, private val theme: ProductTheme) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    var share = 0f
        set(value) {
            val next = value.coerceIn(0f, 1f)
            if (field == next) return
            field = next
            invalidate()
        }

    init { layoutParams = LinearLayout.LayoutParams(-1, theme.dp(HEIGHT)) }

    override fun onDraw(canvas: Canvas) {
        val round = height / 2f
        paint.color = theme.track
        canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), round, round, paint)
        if (share <= 0f) return
        paint.color = theme.accent
        canvas.drawRoundRect(0f, 0f, maxOf(height.toFloat(), width * share), height.toFloat(), round, round, paint)
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.className = "android.widget.ProgressBar"
        info.rangeInfo = AccessibilityNodeInfo.RangeInfo.obtain(AccessibilityNodeInfo.RangeInfo.RANGE_TYPE_PERCENT, 0f, 100f, (share * 100).roundToInt().toFloat())
    }

    private companion object { const val HEIGHT = 4 }
}

internal class ProductCheck(context: Context, private val theme: ProductTheme) : CompoundButton(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val mark = ProductGlyphs.paint(theme.onAccent)

    init {
        buttonDrawable = null
        background = theme.ripple(android.graphics.Color.TRANSPARENT, 24)
        isClickable = true
        isFocusable = true
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val size = theme.dp(ProductTheme.MIN_TARGET_DP)
        setMeasuredDimension(size, size)
    }

    override fun onDraw(canvas: Canvas) {
        val radius = theme.dp(SIZE) / 2f
        val x = width / 2f
        val y = height / 2f
        if (!isChecked) {
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = theme.px(1.5f)
            paint.color = theme.off
            canvas.drawCircle(x, y, radius - paint.strokeWidth / 2f, paint)
            return
        }
        paint.style = Paint.Style.FILL
        paint.color = theme.accent
        canvas.drawCircle(x, y, radius, paint)
        val size = theme.dp(MARK).toFloat()
        canvas.save()
        canvas.translate(x - size / 2f, y - size / 2f)
        ProductGlyphs.draw(canvas, "check", mark, size, size, ProductGlyphs.STROKE_BOLD)
        canvas.restore()
    }

    override fun getAccessibilityClassName() = "android.widget.CheckBox"

    private companion object {
        const val SIZE = 26
        const val MARK = 16
    }
}

internal class ProductPhotoCell(context: Context, private val theme: ProductTheme) : FrameLayout(context) {
    enum class Look(val line: Int, val number: Int, val corner: Int, val inset: Int, val numberRadius: Int) {
        GRID(4, 26, 0, 10, 7), STRIP(3, 21, 5, 7, 5), FILM(2, 9, 5, 4, 3);

        fun orderText(place: Int): String? = if (this == FILM || place == 0) null else place.toString()
    }

    val image = object : ImageView(context) {
        override fun requestLayout() { if (width == 0) super.requestLayout() }
    }.apply { scaleType = ImageView.ScaleType.CENTER_CROP }
    private var tick: ProductSentMark? = null
    private var framed = false
    private val line = View(context)
    private val number = ProductLabel(context).apply {
        gravity = Gravity.CENTER
        includeFontPadding = false
        typeface = ProductType.face(true)
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private var look = Look.GRID
    var order = 0
        private set

    init {
        isFocusable = true
        addView(image, LayoutParams(-1, -1))
        addView(line, LayoutParams(-1, -1))
        addView(number)
        show(Look.GRID)
    }

    fun show(next: Look) {
        look = next
        clipToOutline = look.corner > 0
        foreground = theme.ripple(android.graphics.Color.TRANSPARENT, look.corner)
        if (look == Look.FILM) {
            val space = theme.dp(ProductTheme.MIN_TARGET_DP) - theme.dp(42)
            background = InsetDrawable(theme.rounded(theme.tile, look.corner), space / 2, 0, space - space / 2, 0)
        }
        number.layoutParams = LayoutParams(-2, theme.dp(look.number), Gravity.TOP or Gravity.END).apply {
            setMargins(0, theme.dp(look.inset), theme.dp(look.inset), 0)
        }
        number.minWidth = theme.dp(look.number)
        number.setTextSize(android.util.TypedValue.COMPLEX_UNIT_DIP, if (look == Look.GRID) ProductType.VALUE else ProductType.CAPTION)
        val side = theme.dp(4)
        number.setPadding(side, 0, side, 0)
        paint()
    }

    fun choose(place: Int) {
        if (place == order) return
        order = place
        paint()
    }

    fun blank(on: Boolean) {
        val shown = if (on) 0f else 1f
        for (part in 0 until childCount) getChildAt(part).alpha = shown
    }

    fun sent(state: SentPhotos.State) {
        if (state == SentPhotos.State.NONE && tick == null) return
        val mark = tick ?: ProductSentMark(context, theme).also {
            tick = it
            val size = theme.dp(if (look == Look.FILM) 11 else SENT_DP)
            val inset = theme.dp(if (look == Look.FILM) 4 else 6)
            addView(it, LayoutParams(size, size, Gravity.BOTTOM or Gravity.START).apply { setMargins(inset, 0, 0, inset) })
        }
        mark.show(state)
    }

    fun enlargeable() {
        val inset = theme.dp(7)
        addView(ProductShadedGlyph(context, theme, "expand"), LayoutParams(theme.dp(SENT_DP), theme.dp(SENT_DP), Gravity.BOTTOM or Gravity.END).apply { setMargins(0, 0, inset, inset) })
    }

    fun frame(on: Boolean) {
        framed = on
        image.alpha = if (on) 1f else FAINT
        paint()
    }

    private fun paint() {
        val on = order > 0
        number.text = look.orderText(order)
        if (look == Look.FILM) {
            line.background = if (!framed) null else theme.rounded(android.graphics.Color.TRANSPARENT, look.corner).apply { setStroke(theme.dp(look.line), MacPalette.ON_VEIL) }
            number.visibility = if (on) VISIBLE else GONE
            number.background = theme.rounded(theme.accent, look.numberRadius).apply { setStroke(theme.dp(1), MacPalette.ON_VEIL) }
            isSelected = framed
            return
        }
        line.background = if (!on) null else theme.rounded(android.graphics.Color.TRANSPARENT, 0).apply {
            cornerRadius = theme.dp(look.corner).toFloat()
            setStroke(theme.dp(look.line), theme.accent)
        }
        number.visibility = if (on) VISIBLE else GONE
        number.background = theme.rounded(theme.accent, look.numberRadius)
        number.setTextColor(theme.onAccent)
        isSelected = on
        val inside = on && look == Look.GRID
        background = theme.rounded(if (inside) theme.background else theme.tile, 0).apply { cornerRadius = theme.dp(look.corner).toFloat() }
        val scale = if (inside) .9f else 1f
        image.scaleX = scale
        image.scaleY = scale
        if (android.os.Build.VERSION.SDK_INT >= 30) stateDescription = if (on) UiText.format("{0}번째로 고름", order) else null
    }

    override fun getAccessibilityClassName() = "android.widget.CheckBox"

    companion object {
        const val STRIP_DP = 72
        private const val SENT_DP = 16
        private const val FAINT = .62f
    }
}

internal class ProductShadedGlyph(context: Context, private val theme: ProductTheme, private val name: String) : View(context) {
    private val paint = ProductGlyphs.paint(MacPalette.ON_VEIL).apply { setShadowLayer(theme.px(2f), 0f, 0f, MacPalette.BLACK) }

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    override fun onDraw(canvas: Canvas) = ProductGlyphs.draw(canvas, name, paint, width.toFloat(), height.toFloat(), ProductGlyphs.STROKE_CHECK)
}

internal class ProductPickBox(context: Context, private val theme: ProductTheme) : CompoundButton(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val mark = ProductGlyphs.paint(theme.onAccent)

    init {
        buttonDrawable = null
        background = theme.ripple(android.graphics.Color.TRANSPARENT, 24)
        isFocusable = true
    }

    fun show(on: Boolean) {
        isChecked = on
        contentDescription = UiText.text(if (on) "고르기 풀기" else "고르기")
    }

    override fun toggle() = Unit

    override fun onDraw(canvas: Canvas) {
        val half = theme.px(12f)
        val round = theme.px(7f)
        val edge = theme.px(2f)
        paint.style = if (isChecked) Paint.Style.FILL else Paint.Style.STROKE
        paint.strokeWidth = edge
        paint.color = if (isChecked) theme.accent else MacPalette.ON_VEIL
        val inset = if (isChecked) 0f else edge / 2f
        canvas.drawRoundRect(width / 2f - half + inset, height / 2f - half + inset, width / 2f + half - inset, height / 2f + half - inset, round, round, paint)
        if (!isChecked) return
        val size = theme.px(16f)
        canvas.save()
        canvas.translate((width - size) / 2f, (height - size) / 2f)
        ProductGlyphs.draw(canvas, "check", mark, size, size, ProductGlyphs.STROKE_BOLD)
        canvas.restore()
    }

    override fun getAccessibilityClassName() = "android.widget.CheckBox"
}

internal class ProductRowCover(activity: Activity, ui: ProductComponents, glyph: String) : FrameLayout(activity) {
    private val theme = ui.theme
    private val symbol = ui.rowSymbol(glyph)
    private val picture = ImageView(activity).apply {
        scaleType = ImageView.ScaleType.CENTER_CROP
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) = outline.setRoundRect(0, 0, view.width, view.height, theme.dp(9).toFloat())
        }
        visibility = GONE
    }

    init {
        addView(symbol, LayoutParams(-2, -2, Gravity.CENTER_VERTICAL))
        addView(picture, LayoutParams(theme.dp(SIZE), theme.dp(SIZE)))
        layoutParams = LinearLayout.LayoutParams(-2, -2)
    }

    fun show(cover: Bitmap?) {
        picture.setImageBitmap(cover)
        picture.visibility = if (cover == null) GONE else VISIBLE
        symbol.visibility = if (cover == null) VISIBLE else GONE
    }

    private companion object { const val SIZE = 38 }
}

internal class ProductSentMark(context: Context, private val theme: ProductTheme) : View(context) {
    private val paint = ProductGlyphs.paint(MacPalette.ON_VEIL).apply { setShadowLayer(theme.px(2f), 0f, 0f, MacPalette.BLACK) }
    private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = MacPalette.ON_VEIL
        style = Paint.Style.STROKE
        strokeWidth = theme.px(2f)
    }
    private val turning = ValueAnimator.ofFloat(0f, 360f).apply {
        duration = TURN_MS
        repeatCount = ValueAnimator.INFINITE
        interpolator = null
        addUpdateListener {
            angle = it.animatedValue as Float
            invalidate()
        }
    }
    private var angle = 0f
    private var state = SentPhotos.State.NONE

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    fun show(next: SentPhotos.State) {
        if (next == state) return
        state = next
        visibility = if (next == SentPhotos.State.NONE) INVISIBLE else VISIBLE
        turn()
        invalidate()
    }

    override fun onVisibilityAggregated(visible: Boolean) {
        super.onVisibilityAggregated(visible)
        turn()
    }

    private fun turn() {
        val on = state == SentPhotos.State.SENDING && isShown && ProductMotion.on
        if (on == turning.isStarted) return
        if (on) turning.start() else {
            turning.cancel()
            angle = 0f
            invalidate()
        }
    }

    override fun onDraw(canvas: Canvas) {
        if (state == SentPhotos.State.SENT) return ProductGlyphs.draw(canvas, "check", paint, width.toFloat(), height.toFloat(), ProductGlyphs.STROKE_CHECK)
        val edge = theme.px(1f)
        ring.alpha = FAINT
        canvas.drawOval(edge, edge, width - edge, height - edge, ring)
        ring.alpha = 255
        canvas.drawArc(edge, edge, width - edge, height - edge, angle - 135f, 90f, false, ring)
    }

    private companion object {
        const val TURN_MS = 800L
        const val FAINT = 102
    }
}

internal class ProductSwatches(
    context: Context,
    private val theme: ProductTheme,
    selected: AccentPreset,
    choose: (AccentPreset) -> Unit,
) : ProductEqualRow(context, gap = 0, lineGap = 0, grid = true) {
    init {
        AccentPreset.entries.forEach { preset ->
            val on = preset == selected
            addView(FrameLayout(context).apply {
                minimumWidth = theme.dp(ProductTheme.MIN_TARGET_DP)
                minimumHeight = minimumWidth
                isFocusable = true
                contentDescription = UiText.text(preset.label)
                background = theme.ripple(android.graphics.Color.TRANSPARENT, 24)
                setOnClickListener { if (!on) choose(preset) }
                addView(View(context).apply {
                    background = android.graphics.drawable.LayerDrawable(arrayOf(
                        theme.circle(if (on) theme.label else android.graphics.Color.TRANSPARENT),
                        theme.circle(if (on) theme.surface else android.graphics.Color.TRANSPARENT),
                        theme.circle(preset.fill),
                    )).apply {
                        setLayerInset(1, theme.dp(2), theme.dp(2), theme.dp(2), theme.dp(2))
                        setLayerInset(2, theme.dp(RING), theme.dp(RING), theme.dp(RING), theme.dp(RING))
                    }
                }, FrameLayout.LayoutParams(theme.dp(DOT + 2 * RING), theme.dp(DOT + 2 * RING), Gravity.CENTER))
                if (on) addView(ProductGlyphView(context, "check", theme.onAccent, ProductGlyphs.STROKE_BOLD), FrameLayout.LayoutParams(theme.dp(16), theme.dp(16), Gravity.CENTER))
                isSelected = on
            })
        }
    }

    private companion object {
        const val DOT = 28
        const val RING = 5
    }
}
