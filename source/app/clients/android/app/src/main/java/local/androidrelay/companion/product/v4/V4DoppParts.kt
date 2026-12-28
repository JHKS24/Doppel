package local.androidrelay.companion.product.v4

import android.app.Activity
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ReplacementSpan
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDraftLayout
import local.androidrelay.companion.product.ProductGlyphDrawable
import local.androidrelay.companion.product.ProductGlyphView
import local.androidrelay.companion.product.ProductLabel
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.ProductPageBody
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductType

internal object V4ComposerHeight {
    private const val MAX_SHARE = .56f

    fun limit(available: Int) = (available * MAX_SHARE).toInt()

    fun noteSpace(available: Int, input: Int) = (available - input).coerceAtLeast(0)

    fun page(available: Int, bar: Int, row: Int, divider: Int) =
        maxOf(available, divider + kotlin.math.ceil((bar + row) / (1f - MAX_SHARE)).toInt())
}

internal class V4ChatViewport(private val page: ProductPage, ui: ProductComponents) : ScrollView(page.context) {
    private val row = ui.theme.dp(ProductTheme.MIN_TARGET_DP)
    private val divider = ui.theme.dp(1).coerceAtLeast(1)

    init {
        page.scroll.isNestedScrollingEnabled = true
        addView(page)
    }

    override fun measureChildWithMargins(child: View, widthSpec: Int, widthUsed: Int, heightSpec: Int, heightUsed: Int) {
        val room = MeasureSpec.getSize(heightSpec) - paddingTop - paddingBottom - heightUsed
        val height = V4ComposerHeight.page(room, page.barHeight, row, divider)
        val width = getChildMeasureSpec(widthSpec, paddingLeft + paddingRight + widthUsed, child.layoutParams.width)
        child.measure(width, MeasureSpec.makeMeasureSpec(height, MeasureSpec.EXACTLY))
    }
}

internal abstract class V4DoppParts(protected val activity: Activity, protected val ui: ProductComponents) {
    protected val theme = ui.theme
    protected val actions get() = HelperScreenModel.actions
    protected val twentyFour get() = android.text.format.DateFormat.is24HourFormat(activity)

    protected fun dp(value: Int) = theme.dp(value)

    protected fun words(value: CharSequence, size: Float = ProductType.BODY, color: Int = theme.label, strong: Boolean = false) =
        ui.text(value, size, color, strong)

    protected fun small(value: CharSequence, color: Int = theme.secondary) = ui.text(value, ProductType.VALUE, color)

    protected fun TextView.numbers() = apply { fontFeatureSettings = "tnum" }
    protected fun TextView.selectable() = ui.selectable(this)

    protected fun glyph(name: String, color: Int) = ProductGlyphView(activity, name, color)

    protected fun spinner() = ProgressBar(activity, null, android.R.attr.progressBarStyleSmall).apply {
        isIndeterminate = true
        indeterminateTintList = ColorStateList.valueOf(theme.secondary)
    }

    protected fun row(fill: LinearLayout.() -> Unit) = LinearLayout(activity).apply {
        gravity = Gravity.CENTER_VERTICAL
        fill()
    }

    protected fun marked(mark: View, text: View, size: Int = 16, end: View? = null) = row {
        addView(mark, LinearLayout.LayoutParams(dp(size), dp(size)))
        addView(text, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
        if (end != null) addView(end)
    }

    protected fun warningLine(text: String) = marked(glyph("alert", theme.warning), small(text, theme.label))

    protected fun stack(gap: Int, fill: LinearLayout.() -> Unit) = ui.column().apply {
        tag = gap
        fill()
    }

    protected fun box(gap: Int = 8, fill: LinearLayout.() -> Unit) = ui.box().apply {
        tag = gap
        fill()
    }

    protected fun LinearLayout.add(view: View, top: Int? = null, start: Boolean = false, side: Int = 0) {
        val gap = top ?: if (childCount == 0) 0 else (tag as? Int ?: 0)
        addView(view, LinearLayout.LayoutParams(if (start) -2 else -1, -2).apply {
            topMargin = dp(gap)
            leftMargin = dp(side)
            rightMargin = dp(side)
        })
    }

    protected fun group(label: String, gap: Int = 8, fill: LinearLayout.() -> Unit): View = stack(gap) {
        add(ui.text(label, ProductType.CAPTION, theme.secondary, strong = true).apply { isAccessibilityHeading = true })
        fill()
    }

    protected fun fact(name: String, value: View) = LinearLayout(activity).apply {
        val narrow = theme.roomForControls < 340
        if (narrow) orientation = LinearLayout.VERTICAL
        addView(small(name), LinearLayout.LayoutParams(if (narrow) -1 else dp(64), -2))
        addView(value, if (narrow) LinearLayout.LayoutParams(-1, -2) else LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(8) })
    }

    protected fun inputRow(field: EditText, send: View, attach: View? = null) = row {
        minimumHeight = dp(48)
        ProductDraftLayout.scrollInside(field)
        if (attach != null) addView(attach)
        addView(field, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(if (attach == null) 12 else 0) })
        addView(send)
    }

    protected fun footer(content: View) = ui.column().apply {
        addView(ui.rule())
        addView(FrameLayout(activity).apply {
            addView(ProductPageBody(activity, dp(ProductTheme.PAGE_WIDTH)).apply { addView(content, LinearLayout.LayoutParams(-1, -2)) },
                FrameLayout.LayoutParams(-1, -2, Gravity.CENTER_HORIZONTAL))
        }, LinearLayout.LayoutParams(-1, -2))
    }

    protected fun planLimit(keySaved: Boolean, settings: (String) -> Unit, retry: () -> Unit): View = stack(4) {
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        add(ui.caption("ChatGPT"))
        add(words(UiText.text("사용 한도에 도달했어요"), strong = true))
        add(small(HelperWords.planLimitDetail))
        add(V4FlowLayout(activity, dp(8)).apply {
            addView(ui.smallButton(UiText.text("사용량 관리")) { actions?.openProvider(HelperProviderPage.CHATGPT_USAGE) })
            if (!keySaved) addView(ui.smallButton(UiText.text("API 키 넣기")) { settings(V4HelperPages.KEY) })
            addView(ui.enabled(ui.link(UiText.text("다시 시도"), retry), HelperScreenModel.state.run { !working && !attachmentsHoldSending }))
        }, top = 8)
    }

    protected fun pressed(view: TextView, glyph: String, state: String? = null, press: () -> Unit) = view.apply {
        val mark = ProductGlyphDrawable(glyph, currentTextColor, dp(16), theme.px(1f))
        setCompoundDrawablesRelative(null, null, mark, null)
        compoundDrawablePadding = dp(4)
        gravity = Gravity.CENTER_VERTICAL or Gravity.START
        minimumHeight = dp(48)
        isFocusable = true
        background = theme.ripple(android.graphics.Color.TRANSPARENT, 12)
        if (Build.VERSION.SDK_INT >= 30) stateDescription = state
        setOnClickListener { press() }
    }

    protected fun menuButton(value: CharSequence, press: () -> Unit) =
        pressed(ui.text(value, ProductType.VALUE, theme.secondary), "down", press = press)

    protected fun disclosure(label: String, open: Boolean, press: () -> Unit) =
        pressed(ui.text(label, ProductType.VALUE, theme.secondary), if (open) "up" else "down", UiText.text(if (open) "펼쳐짐" else "접힘"), press)

    protected fun evidence(lines: List<HelperEvidenceLine>): View = box(10) {
        lines.forEach { line ->
            add(LinearLayout(activity).apply {
                addView(ui.caption(line.time).apply { typeface = Typeface.MONOSPACE; numbers() }, LinearLayout.LayoutParams(-2, -2))
                addView(words(masked(line.text), ProductType.CAPTION).selectable(), LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(12) })
            })
        }
    }

    protected fun masked(text: HelperMaskedText): CharSequence {
        val out = SpannableStringBuilder()
        text.parts.forEach { part ->
            when (part) {
                is HelperMaskedText.Part.Text -> out.append(part.value)
                is HelperMaskedText.Part.Masked -> {
                    val start = out.length
                    out.append(part.name)
                    out.setSpan(V4MaskedPill(theme.pick, theme.link, dp(8).toFloat(), dp(8).toFloat()), start, out.length,
                        Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
            }
        }
        return out
    }

    protected fun judgeNote(note: HelperJudgeNote, add: (View, Boolean) -> Unit) =
        listOf(UiText.text("하는 일") to note.what, UiText.text("읽는 것") to note.reads, UiText.text("바꾸는 것") to note.changes,
            UiText.text("되돌리기") to note.undo, UiText.text("연결 대상") to note.connects, UiText.text("이유") to note.why)
            .filter { it.second.isNotBlank() }.forEach { (name, value) ->
                add(ui.caption(name), true)
                add(small(value, theme.label), false)
            }
}

internal class V4Thumbnails(private val activity: Activity, private val ui: ProductComponents) {
    private val pictures = HashMap<String, Bitmap?>()

    fun keep(ids: Set<String>) { pictures.keys.retainAll(ids) }

    fun view(item: HelperAttachmentItem, size: Int): View {
        val theme = ui.theme
        val picture = item.thumbnail?.let { bytes ->
            pictures.getOrPut(item.id) { runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }.getOrNull() }
        }
        val corner = if (size >= 36) 9 else 5
        if (picture != null) return ImageView(activity).apply {
            setImageBitmap(picture)
            scaleType = ImageView.ScaleType.CENTER_CROP
            background = theme.rounded(theme.tile, corner)
            outlineProvider = ViewOutlineProvider.BACKGROUND
            clipToOutline = true
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        return FrameLayout(activity).apply {
            background = theme.rounded(theme.tile, corner)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            val mark = theme.dp(if (size >= 40) size / 2 else 12)
            addView(ProductGlyphView(activity, if (item.kind == HelperAttachmentItem.Kind.IMAGE) "photo" else "file", theme.secondary),
                FrameLayout.LayoutParams(mark, mark, Gravity.CENTER))
        }
    }
}

internal class V4MaskedPill(private val fill: Int, private val ink: Int, private val radius: Float, private val padding: Float) : ReplacementSpan() {
    private fun pen(base: Paint) = Paint(base).apply { typeface = ProductType.face(true) }

    override fun getSize(paint: Paint, text: CharSequence, start: Int, end: Int, fm: Paint.FontMetricsInt?): Int {
        if (fm != null) paint.getFontMetricsInt(fm)
        return Math.ceil((pen(paint).measureText(text, start, end) + padding * 2).toDouble()).toInt()
    }

    override fun draw(canvas: Canvas, text: CharSequence, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
        val pen = pen(paint)
        val width = pen.measureText(text, start, end) + padding * 2
        val metrics = pen.fontMetrics
        val inset = padding / 3
        pen.color = fill
        canvas.drawRoundRect(RectF(x, y + metrics.ascent - inset, x + width, y + metrics.descent + inset), radius, radius, pen)
        pen.color = ink
        canvas.drawText(text, start, end, x + padding, y.toFloat(), pen)
    }
}

internal class V4FlowLayout(context: Context, private val gap: Int, private val lineGap: Int = gap) : ViewGroup(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val available = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
        val childWidth = MeasureSpec.makeMeasureSpec(available, MeasureSpec.AT_MOST)
        val childHeight = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        var x = 0; var y = 0; var line = 0; var widest = 0
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child.visibility == GONE) continue
            child.measure(childWidth, childHeight)
            if (x > 0 && x + child.measuredWidth > available) { x = 0; y += line + lineGap; line = 0 }
            if (child is ProductLabel && child.isLink && child.translationX == 0f) {
                val padding = child.paddingStart + child.paddingEnd
                val start = if (x == 0) 0 else padding / 2
                if (child.paddingStart != start) {
                    child.setPaddingRelative(start, child.paddingTop, padding - start, child.paddingBottom)
                    child.measure(childWidth, childHeight)
                }
            }
            x += child.measuredWidth + gap
            line = maxOf(line, child.measuredHeight)
            widest = maxOf(widest, x - gap)
        }
        setMeasuredDimension(resolveSize(widest + paddingLeft + paddingRight, widthMeasureSpec), y + line + paddingTop + paddingBottom)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val available = r - l - paddingLeft - paddingRight
        val rtl = layoutDirection == LAYOUT_DIRECTION_RTL
        var y = paddingTop
        var index = 0
        while (index < childCount) {
            val start = index
            var used = 0
            var height = 0
            while (index < childCount) {
                val child = getChildAt(index)
                if (child.visibility != GONE) {
                    if (used > 0 && used + child.measuredWidth > available) break
                    used += child.measuredWidth + gap
                    height = maxOf(height, child.measuredHeight)
                }
                index++
            }
            var x = 0
            for (item in start until index) {
                val child = getChildAt(item)
                if (child.visibility == GONE) continue
                val left = if (rtl) r - l - paddingRight - x - child.measuredWidth else paddingLeft + x
                val top = y + (height - child.measuredHeight) / 2
                child.layout(left, top, left + child.measuredWidth, top + child.measuredHeight)
                x += child.measuredWidth + gap
            }
            y += height + lineGap
        }
    }
}
