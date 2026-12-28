package local.androidrelay.companion.product

import android.app.Activity
import android.graphics.Canvas
import android.graphics.Outline
import android.graphics.Paint
import android.view.Gravity
import android.view.View
import android.view.ViewOutlineProvider
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText

internal class ProductCell(activity: Activity, private val theme: ProductTheme, val row: ProductRow) : FrameLayout(activity) {
    private var first = true
    private var last = true
    private val divider = Paint().apply { color = theme.border }
    private val card = object : FrameLayout(activity) {
        override fun dispatchDraw(canvas: Canvas) {
            super.dispatchDraw(canvas)
            if (last) return
            val thin = theme.dp(1).coerceAtLeast(1)
            val start = theme.dp(ProductPlace.PANEL.start)
            val left = if (layoutDirection == LAYOUT_DIRECTION_RTL) 0 else start
            canvas.drawRect(left.toFloat(), (height - thin).toFloat(), (left + width - start).toFloat(), height.toFloat(), divider)
        }
    }

    init {
        card.setBackgroundColor(theme.surface)
        card.outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) {
                val round = theme.dp(RADIUS)
                outline.setRoundRect(0, if (first) 0 else -round, view.width, view.height + if (last) 0 else round, round.toFloat())
            }
        }
        card.clipToOutline = true
        card.addView(row, LayoutParams(-1, -2))
        addView(card, LayoutParams(-1, -2))
        setPadding(theme.dp(ProductTheme.GUTTER), 0, theme.dp(ProductTheme.GUTTER), 0)
    }

    fun place(at: Int, count: Int) {
        val top = at == 0
        val bottom = at == count - 1
        if (top == first && bottom == last) return
        first = top
        last = bottom
        card.invalidateOutline()
        card.invalidate()
    }

    private companion object { const val RADIUS = 16 }
}

internal class ProductCrumbs(activity: Activity, private val ui: ProductBasicParts) : HorizontalScrollView(activity) {
    private val theme = ui.theme
    private val line = LinearLayout(activity).apply { gravity = Gravity.CENTER_VERTICAL }
    private var shown: List<String> = emptyList()

    init {
        isHorizontalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        isHorizontalFadingEdgeEnabled = true
        setFadingEdgeLength(theme.dp(24))
        line.setPadding(theme.dp(18), 0, theme.dp(18), 0)
        addView(line, LayoutParams(-2, -2))
        layoutParams = LinearLayout.LayoutParams(-1, -2)
    }

    fun show(names: List<String>, pick: (Int) -> Unit) {
        if (names == shown) return
        shown = names
        line.removeAllViews()
        names.forEachIndexed { index, name ->
            if (index > 0) line.addView(ProductGlyphView(context, "chev", theme.secondary), LinearLayout.LayoutParams(theme.dp(16), theme.dp(16)))
            line.addView(crumb(name, index == names.lastIndex) { pick(index) }, LinearLayout.LayoutParams(-2, -2))
        }
        post { fullScroll(FOCUS_RIGHT) }
    }

    private fun crumb(name: String, here: Boolean, open: () -> Unit): TextView =
        ui.text(name, ProductType.VALUE, if (here) theme.label else theme.secondary, strong = here).apply {
            gravity = Gravity.CENTER
            maxLines = 1
            minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
            setPadding(theme.dp(6), 0, theme.dp(6), 0)
            if (here) return@apply
            minimumWidth = theme.dp(ProductTheme.MIN_TARGET_DP)
            isFocusable = true
            background = theme.ripple(android.graphics.Color.TRANSPARENT, 9)
            setOnClickListener { open() }
        }
}

internal class ProductSending(activity: Activity, private val ui: ProductComponents, stop: () -> Unit) : LinearLayout(activity) {
    private val theme = ui.theme
    private val words = ui.line("").apply { accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE }
    private val bar = ui.progress()

    init {
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(ProductBasicParts.BUTTON_HEIGHT)
        layoutParams = LayoutParams(-1, -2).apply { marginEnd = -theme.dp(12) }
        addView(ui.column().apply {
            addView(words, LayoutParams(-1, -2))
            addView(bar, LayoutParams(-1, theme.dp(4)).apply { topMargin = theme.dp(9) })
        }, LayoutParams(0, -2, 1f))
        addView(ui.iconButton("close", UiText.text("보내기 취소"), action = stop), LayoutParams(theme.dp(ProductTheme.MIN_TARGET_DP), theme.dp(ProductTheme.MIN_TARGET_DP)).apply {
            marginStart = theme.dp(8)
        })
    }

    fun show(text: String, share: Float) {
        if (words.text.toString() != text) words.text = text
        bar.share = share
    }
}
