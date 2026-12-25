package local.androidrelay.companion.product

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.os.Bundle
import android.text.TextPaint
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.R
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.v4.V4PhotoPush
import local.androidrelay.companion.product.v4.V4Trail
import kotlin.math.abs
import kotlin.math.ceil

private fun level(labels: List<TextView>) {
    val words = labels.joinToString("") { it.text }
    labels.filterIsInstance<ProductLabel>().filter { it.level != words }.forEach { it.level = words; it.invalidate() }
}

internal class ProductTile(context: Context, ui: ProductBasicParts, glyph: String, press: () -> Unit) : LinearLayout(context) {
    private val theme = ui.theme
    private val symbol = ProductGlyphView(context, glyph, theme.label)
    val label = ui.caption("").apply { gravity = Gravity.CENTER }

    init {
        orientation = VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        minimumWidth = theme.dp(54)
        isFocusable = true
        background = theme.ripple(Color.TRANSPARENT, 12)
        setOnClickListener { press() }
        addView(symbol, LayoutParams(theme.dp(27), theme.dp(27)))
        addView(label, LayoutParams(-2, -2).apply { topMargin = theme.dp(7) })
        setPadding(theme.dp(3), theme.dp(6), theme.dp(3), theme.dp(6))
    }

    fun show(title: String, usable: Boolean, on: Boolean, words: String) {
        if (label.text.toString() != title) label.text = title
        symbol.color = if (on) theme.link else theme.label
        val dim = if (usable) 1f else ProductTheme.DISABLED
        if (alpha != dim) alpha = dim
        if (contentDescription != words) contentDescription = words
        isSelected = on
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.className = "android.widget.Button"
    }
}

internal class ProductTileGrid(context: Context) : ViewGroup(context) {
    private var columns = MOST
    private var tops = intArrayOf()

    private fun shown() = (0 until childCount).map(::getChildAt).filter { it.visibility != View.GONE }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val free = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        val shown = shown()
        level(shown.filterIsInstance<ProductTile>().map { it.label })
        shown.forEach { it.measure(free, free) }
        columns = columns(shown.maxOfOrNull { it.measuredWidth } ?: 0, width)
        val cell = width / columns
        var height = 0
        val lines = shown.chunked(columns)
        tops = IntArray(lines.size)
        lines.forEachIndexed { index, line ->
            tops[index] = height
            line.forEach { it.measure(MeasureSpec.makeMeasureSpec(cell, MeasureSpec.EXACTLY), free) }
            val tall = line.maxOf { it.measuredHeight }
            line.forEach { it.measure(MeasureSpec.makeMeasureSpec(cell, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(tall, MeasureSpec.EXACTLY)) }
            height += tall
        }
        setMeasuredDimension(width, height)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val cell = width / columns
        shown().chunked(columns).forEachIndexed { index, line ->
            line.forEachIndexed { at, view ->
                val x = if (layoutDirection == LAYOUT_DIRECTION_RTL) width - cell * (at + 1) else cell * at
                view.layout(x, tops[index], x + view.measuredWidth, tops[index] + view.measuredHeight)
            }
        }
    }

    companion object {
        const val MOST = 4
        fun columns(widest: Int, room: Int): Int = (MOST downTo 2).firstOrNull { widest * it <= room } ?: 1
    }
}

internal class ProductTileButton(
    context: Context,
    ui: ProductBasicParts,
    glyph: String?,
    title: String,
    main: Boolean = false,
    press: () -> Unit,
) : LinearLayout(context) {
    private val theme = ui.theme
    private val ink = if (main) theme.onStrong else theme.label
    val label = ui.text(title, ProductType.VALUE, ink, strong = true).apply {
        gravity = Gravity.CENTER
        maxLines = 1
    }
    private val full = label.textSize
    val icon = if (glyph == null) 0 else theme.dp(ICON + GAP)
    val words: Int get() = ceil(TextPaint(label.paint).apply { textSize = full }.measureText(label.text.toString())).toInt()

    init {
        gravity = Gravity.CENTER
        isFocusable = true
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        background = theme.ripple(if (main) theme.strong else theme.raised, ProductBasicParts.BUTTON_RADIUS)
        setOnClickListener { press() }
        if (glyph != null) addView(ProductGlyphView(context, glyph, ink), LayoutParams(theme.dp(ICON), theme.dp(ICON)))
        addView(label, LayoutParams(-2, -2))
        setPadding(0, theme.dp(4), 0, theme.dp(4))
    }

    fun show(title: String) { if (label.text.toString() != title) label.text = title }

    fun arrange(face: ProductTileButtons.Face) {
        val size = full * face.scale
        if (label.textSize != size) label.setTextSize(TypedValue.COMPLEX_UNIT_PX, size)
        if (icon == 0) return
        val next = if (face.stacked) VERTICAL else HORIZONTAL
        val place = label.layoutParams as LayoutParams
        val beside = if (face.stacked) 0 else theme.dp(GAP)
        val below = if (face.stacked) theme.dp(2) else 0
        if (orientation == next && place.marginStart == beside && place.topMargin == below) return
        orientation = next
        label.layoutParams = place.apply { marginStart = beside; topMargin = below }
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.className = "android.widget.Button"
    }

    private companion object {
        const val ICON = 20
        const val GAP = 6
    }
}

internal class ProductTileButtons(context: Context, private val theme: ProductTheme, private val spans: List<Int>) : ViewGroup(context) {
    data class Face(val stacked: Boolean, val scale: Float)

    private val gap = theme.dp(8)
    private val columns = spans.sum()
    private val starts = spans.indices.map { spans.take(it).sum() }

    private fun buttons() = (0 until childCount).map { getChildAt(it) as ProductTileButton }

    private fun cell(width: Int) = (width - gap * (columns - 1)) / columns

    private fun left(column: Int, width: Int) = (width - cell(width)) * column / (columns - 1).coerceAtLeast(1)

    private fun wide(index: Int, width: Int) = left(starts[index] + spans[index] - 1, width) + cell(width) - left(starts[index], width)

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val buttons = buttons()
        val face = face(buttons.map { it.words }, buttons.map { it.icon }, buttons.indices.map { wide(it, width) - 2 * theme.dp(SIDE) })
        level(buttons.map { it.label })
        fun measure(tall: Int) = buttons.forEachIndexed { index, button ->
            button.measure(MeasureSpec.makeMeasureSpec(wide(index, width), MeasureSpec.EXACTLY), tall)
        }
        buttons.forEach { it.arrange(face) }
        measure(MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
        val given = MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.EXACTLY
        val tall = if (given) MeasureSpec.getSize(heightMeasureSpec) else buttons.maxOf { it.measuredHeight }
        measure(MeasureSpec.makeMeasureSpec(tall, MeasureSpec.EXACTLY))
        setMeasuredDimension(width, tall)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) = buttons().forEachIndexed { index, button ->
        val from = left(starts[index], width)
        val x = if (layoutDirection == LAYOUT_DIRECTION_RTL) width - from - button.measuredWidth else from
        button.layout(x, 0, x + button.measuredWidth, button.measuredHeight)
    }

    companion object {
        private const val SIDE = 6

        fun face(words: List<Int>, icons: List<Int>, rooms: List<Int>): Face {
            if (words.indices.all { words[it] + icons[it] <= rooms[it] }) return Face(false, 1f)
            val scale = words.indices.minOf { rooms[it].toFloat() / words[it].coerceAtLeast(1) }.coerceIn(0f, 1f)
            return Face(icons.any { it > 0 }, scale)
        }
    }
}

internal class ProductSendHead(context: Context, private val ui: ProductComponents, stop: String, action: () -> Unit, cancelClipboard: () -> Unit) : FrameLayout(context) {
    var toggled: () -> Unit = {}
    var grabbed: (Float) -> Unit = {}
    var pulled: (Float) -> Unit = {}
    var let: (Float) -> Unit = {}
    var stowing: () -> Unit = {}
    private val theme = ui.theme
    private val line = ui.sectionCaption("").apply {
        gravity = Gravity.CENTER_VERTICAL or Gravity.START
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        setPadding(theme.dp(12), 0, 0, 0)
        accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        setAutoSizeTextTypeUniformWithConfiguration(LEAST, ProductType.CAPTION.toInt(), 1, TypedValue.COMPLEX_UNIT_SP)
        accessibilityDelegate = object : AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                if (able && place >= 0) info.addAction(AccessibilityNodeInfo.AccessibilityAction(R.id.product_photos_hide, UiText.text("사진 숨기기")))
            }

            override fun performAccessibilityAction(host: View, action: Int, arguments: Bundle?): Boolean {
                if (action != R.id.product_photos_hide) return super.performAccessibilityAction(host, action, arguments)
                stowing()
                return true
            }
        }
    }
    private val close = ui.iconButton("close", stop, theme.secondary, 20, action)
    private val clipboard = ui.link(UiText.text("클립보드 작업 취소"), cancelClipboard).apply {
        maxLines = 1
        maxWidth = theme.dp(144)
        setAutoSizeTextTypeUniformWithConfiguration(LEAST, ProductType.CAPTION.toInt(), 1, TypedValue.COMPLEX_UNIT_SP)
    }
    private val tip = ui.caption("").apply { gravity = Gravity.CENTER_VERTICAL; maxLines = 1; visibility = GONE }
    private val turner = ui.iconButton("up", UiText.text("사진 펼치기"), theme.secondary, 20) { toggled() }
    private val handle = View(context).apply { background = theme.rounded(theme.border, 2) }
    private val bar = ui.progress()
    private val trail = V4Trail()
    private var able = false
    private var unfolds = false
    private var place = 0
    private var hushed = false
    private var faded = 1f
    private var held = false
    private var startX = 0f
    private var startY = 0f

    init {
        addView(LinearLayout(context).apply {
            addView(line, LinearLayout.LayoutParams(0, -1, 1f))
            addView(tip, LinearLayout.LayoutParams(-2, -1).apply { marginStart = theme.dp(12) })
            addView(close, LinearLayout.LayoutParams(theme.dp(HEIGHT), -1))
            addView(clipboard, LinearLayout.LayoutParams(-2, -1))
            addView(turner, LinearLayout.LayoutParams(theme.dp(HEIGHT), -1))
        }, LayoutParams(-1, theme.dp(HEIGHT)))
        addView(bar, LayoutParams(-1, theme.dp(3), Gravity.BOTTOM).apply { setMargins(theme.dp(12), 0, theme.dp(12), theme.dp(6)) })
        addView(handle, LayoutParams(theme.dp(32), theme.dp(4), Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply { topMargin = theme.dp(6) })
        able(false, unfolds = false, force = true)
        show("", null, null)
    }

    fun able(on: Boolean, unfolds: Boolean, force: Boolean = false) {
        if (able == on && this.unfolds == unfolds && !force) return
        able = on
        this.unfolds = unfolds
        handle.visibility = if (on) VISIBLE else GONE
        turnable()
    }

    fun place(to: Int) {
        place = to
        turner.contentDescription = UiText.text(if (to > 0) "사진 접기" else if (to < 0) "사진 보이기" else "사진 펼치기")
        turner.tooltipText = turner.contentDescription
        turnable()
    }

    private fun turnable() {
        val on = able && (unfolds || place < 0)
        turner.visibility = if (on) VISIBLE else GONE
        (tip.layoutParams as LinearLayout.LayoutParams).marginEnd = if (on) 0 else theme.dp(12)
        fit()
    }

    fun turn(open: Float) {
        turner.getChildAt(0).rotation = 180f * open.coerceAtLeast(0f)
        faded = (1f + 2f * open.coerceAtMost(0f)).coerceIn(0f, 1f)
        quiet(hushed)
    }

    fun quiet(on: Boolean) {
        hushed = on
        val shown = if (on) 0f else 1f
        for (view in listOf(line, bar)) view.alpha = shown
        tip.alpha = shown * faded
    }

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        if (!able) return false
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                held = false
                startX = event.rawX
                startY = event.rawY
                trail.start(V4PhotoPush.Point(event.rawX, event.rawY, event.eventTime))
                parent.requestDisallowInterceptTouchEvent(true)
            }
            MotionEvent.ACTION_MOVE -> return begins(event)
        }
        return false
    }

    private fun begins(event: MotionEvent): Boolean {
        if (!held && abs(event.rawY - startY) >= theme.px(SLOP) && abs(event.rawY - startY) > abs(event.rawX - startX)) {
            held = true
            grabbed(event.rawY)
        }
        return held
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!able) return false
        trail.add(V4PhotoPush.Point(event.rawX, event.rawY, event.eventTime))
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> if (begins(event)) pulled(event.rawY)
            MotionEvent.ACTION_UP -> if (held) let(trail.speedY) else toggled()
            MotionEvent.ACTION_CANCEL -> if (held) let(0f)
        }
        return true
    }

    fun show(title: String, job: String?, share: Float?, hint: String = "", clipboardPending: Boolean = false) {
        if (line.text.toString() != title) line.text = title
        val told = if (job == null) hint else ""
        if (tip.text.toString() != told) tip.text = told
        fit()
        val words = job ?: title
        if (line.contentDescription != words) line.contentDescription = words
        close.visibility = if (job == null) GONE else VISIBLE
        clipboard.visibility = if (clipboardPending) VISIBLE else GONE
        bar.visibility = if (share == null) INVISIBLE else VISIBLE
        if (share != null) bar.share = share
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        super.onSizeChanged(width, height, oldWidth, oldHeight)
        post(::fit)
    }

    private fun fit() {
        val full = ceil(TextPaint(line.paint).apply { textSize = tip.textSize }.measureText(line.text.toString()) + tip.paint.measureText(tip.text.toString()))
        val taken = 3 * theme.dp(12) + if (turner.visibility == VISIBLE) theme.dp(HEIGHT) else theme.dp(12)
        val next = if (tip.text.isNotEmpty() && (width == 0 || full + taken <= width)) VISIBLE else GONE
        if (tip.visibility != next) tip.visibility = next
    }

    companion object {
        const val HEIGHT = 48
        private const val LEAST = 7
        private const val SLOP = 6f
    }
}
