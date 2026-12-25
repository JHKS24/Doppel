package local.androidrelay.companion.product

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.LayerDrawable
import android.text.TextPaint
import android.view.Gravity
import android.view.View
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView

internal class ProductSegments(
    activity: Activity,
    private val ui: ProductBasicParts,
    labels: List<String>,
    private val pick: (Int) -> Unit,
) : LinearLayout(activity) {
    private val theme = ui.theme
    private val items: List<TextView>
    private val longest by lazy {
        val paint = TextPaint(items[0].paint).apply { typeface = ProductType.face(true) }
        labels.flatMap { it.split(' ') }.maxOf(paint::measureText)
    }
    var selected = -1
        private set

    init {
        background = theme.rounded(theme.tile, 12)
        items = labels.mapIndexed { index, label ->
            ui.text(label, ProductType.VALUE).apply {
                (this as ProductLabel).level = labels.joinToString("")
                gravity = Gravity.CENTER
                minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
                isFocusable = true
                setOnClickListener { if (index != selected) { show(index); pick(index) } }
                ui.radio(this, false)
            }
        }
        items.forEachIndexed { index, item -> addView(item, place(index, false)) }
        items.forEach { paint(it, false) }
        room(false)
        touchDelegate = ProductReach(this, { it.set(0, 0, width, height) }) { items }
    }

    private fun room(stack: Boolean) = setPadding(theme.dp(3), if (stack) theme.dp(3) else 0, theme.dp(3), if (stack) theme.dp(3) else 0)

    private fun paint(item: TextView, on: Boolean) {
        val lift = if (orientation == VERTICAL) 0 else 3
        item.background = theme.inset(theme.ripple(if (on) theme.segment else Color.TRANSPARENT, 9), lift)
        item.setPadding(theme.dp(4), theme.dp(8 + lift), theme.dp(4), theme.dp(8 + lift))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val each = (MeasureSpec.getSize(widthMeasureSpec) - theme.dp(6) - theme.dp(3) * (items.size - 1)) / items.size
        val stack = longest + theme.dp(8) > each
        if (stack != (orientation == VERTICAL)) {
            orientation = if (stack) VERTICAL else HORIZONTAL
            room(stack)
            items.forEachIndexed { index, item ->
                item.layoutParams = place(index, stack)
                paint(item, item.isSelected)
            }
        }
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }

    private fun place(index: Int, stack: Boolean) =
        if (stack) LayoutParams(-1, -2) else LayoutParams(0, -1, 1f).apply { if (index > 0) marginStart = theme.dp(3) }

    fun show(index: Int) {
        if (index == selected) return
        selected = index
        items.forEachIndexed { at, item ->
            val on = at == index
            item.isSelected = on
            item.typeface = ProductType.face(on)
            item.setTextColor(theme.actionColors(if (on) theme.label else theme.secondary))
            paint(item, on)
        }
    }

    override fun setEnabled(enabled: Boolean) {
        super.setEnabled(enabled)
        items.forEach { it.isEnabled = enabled }
        alpha = if (enabled) 1f else ProductTheme.DISABLED
    }
}

internal class ProductTabs(
    activity: Activity,
    private val ui: ProductBasicParts,
    labels: List<String>,
    private val pick: (Int) -> Unit,
) : HorizontalScrollView(activity) {
    private val theme = ui.theme
    private val items: List<TextView>
    var selected = -1
        private set

    init {
        isHorizontalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        isFillViewport = true
        background = LayerDrawable(arrayOf(ColorDrawable(theme.border))).apply {
            setLayerHeight(0, theme.dp(1).coerceAtLeast(1))
            setLayerGravity(0, Gravity.BOTTOM or Gravity.FILL_HORIZONTAL)
        }
        val side = theme.dp(PAGE_SIDE - GAP / 2)
        val line = LinearLayout(activity).apply { setPadding(side, 0, side, 0) }
        items = labels.mapIndexed { index, label ->
            ui.text(label, strong = true).apply {
                (this as ProductLabel).level = labels.joinToString("")
                gravity = Gravity.CENTER
                minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
                minimumWidth = theme.dp(ProductTheme.MIN_TARGET_DP)
                isFocusable = true
                setPadding(theme.dp(GAP / 2), 0, theme.dp(GAP / 2), 0)
                setOnClickListener { if (index != selected) { show(index); pick(index) } }
                ui.radio(this, false)
            }
        }
        items.forEach { line.addView(it, LinearLayout.LayoutParams(-2, -1)) }
        addView(line, LayoutParams(-2, -2))
        layoutParams = LinearLayout.LayoutParams(-1, -2)
    }

    fun show(index: Int) {
        if (index == selected) return
        selected = index
        items.forEachIndexed { at, item ->
            val on = at == index
            item.isSelected = on
            item.setTextColor(if (on) theme.label else theme.secondary)
            item.background = LayerDrawable(arrayOf(theme.focusable(Color.TRANSPARENT, 9),
                ColorDrawable(if (on) theme.label else Color.TRANSPARENT))).apply {
                setLayerHeight(1, theme.dp(2))
                setLayerGravity(1, Gravity.BOTTOM or Gravity.FILL_HORIZONTAL)
                setLayerInset(1, theme.dp(GAP / 2), 0, theme.dp(GAP / 2), 0)
            }
            item.setPadding(theme.dp(GAP / 2), 0, theme.dp(GAP / 2), 0)
        }
        items.getOrNull(index)?.let { item -> post { reveal(item) } }
    }

    private fun reveal(item: View) {
        val from = item.left - theme.dp(PAGE_SIDE)
        val to = item.right + theme.dp(PAGE_SIDE)
        if (from < scrollX) smoothScrollTo(from.coerceAtLeast(0), 0) else if (to > scrollX + width) smoothScrollTo(to - width, 0)
    }

    private companion object {
        const val PAGE_SIDE = 24
        const val GAP = 24
    }
}
