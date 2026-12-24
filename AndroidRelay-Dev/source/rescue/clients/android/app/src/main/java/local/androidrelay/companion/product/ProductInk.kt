package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Canvas
import android.graphics.Rect
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.roundToInt

private class ProductInk {
    private val bounds = Rect()

    fun align(view: TextView, canvas: Canvas, level: String? = null) {
        val caret = if (view is android.widget.EditText) view.textCursorDrawable as? ProductCaret else null
        caret?.shift = 0f
        val lines = view.layout ?: return
        val count = lines.lineCount
        if (count == 0 || count > view.maxLines || view.scrollY != 0 || view.scrollX != 0) return
        val hint = view.text.isEmpty()
        val text = if (hint) view.hint ?: return else lines.text
        if (text.isEmpty()) return
        val last = count - 1
        val firstEnd = if (hint) text.length else lines.getLineVisibleEnd(0)
        view.paint.getTextBounds(text, 0, firstEnd, bounds)
        if (bounds.isEmpty) return
        val origin = view.baseline - lines.getLineBaseline(0)
        var top = view.baseline + bounds.top
        var dx = 0f
        val icons = if (view.compoundPaddingLeft > view.paddingLeft || view.compoundPaddingRight > view.paddingRight)
            view.compoundDrawables else null
        val leading = icons?.get(0) as? ProductGlyphDrawable
        val trailing = icons?.get(2) as? ProductGlyphDrawable
        val centered = view.gravity and Gravity.HORIZONTAL_GRAVITY_MASK == Gravity.CENTER_HORIZONTAL
        if (centered && last == 0 && !hint && lines.getEllipsisCount(0) == 0) {
            val width = lines.getLineMax(0).toInt()
            val start = lines.width / 2 - width / 2
            val left = if (leading == null) start + view.paddingLeft + bounds.left.toFloat()
                else lines.getLineLeft(0) + view.paddingLeft + leading.insetX
            val right = if (trailing == null) start + view.compoundPaddingLeft + bounds.right.toFloat()
                else view.width - view.paddingRight + lines.getLineRight(0) - lines.width - trailing.insetX
            val shift = (view.width - left - right) / 2f
            if (kotlin.math.abs(shift) <= view.textSize * .15f)
                dx = if (icons == null) kotlin.math.floor(shift) else shift.roundToInt().toFloat()
        }
        if (last > 0) {
            view.paint.getTextBounds(text, lines.getLineStart(last), lines.getLineVisibleEnd(last), bounds)
            if (bounds.isEmpty) return
        }
        if (level != null && last == 0) {
            view.paint.getTextBounds(level, 0, level.length, bounds)
            top = view.baseline + bounds.top
        }
        val bottom = origin + lines.getLineBaseline(last) + bounds.bottom
        val height = view.height + view.paddingTop - view.paddingBottom
        val center = if (centered && last == 0) (height / 2).toFloat() else height / 2f
        val shift = center - (top + bottom) / 2f
        val dy = if (kotlin.math.abs(shift) <= view.textSize * .2f && top + shift >= 0 && bottom + shift <= view.height) shift else 0f
        if (leading != null) {
            leading.dx = if (centered) (0..last).minOf { lines.getLineLeft(it) } else 0f
            leading.dy = -dy
        }
        if (trailing != null) {
            trailing.dx = if (centered) (0..last).maxOf { lines.getLineRight(it) } - lines.width else 0f
            trailing.dy = -dy
        }
        if (last == 0) caret?.shift = -dy
        canvas.translate(dx, dy)
    }
}

internal class ProductCaret(theme: ProductTheme) : android.graphics.drawable.GradientDrawable() {
    var shift = 0f

    init {
        setColor(theme.link)
        setSize(theme.dp(2), 0)
    }

    override fun draw(canvas: Canvas) {
        val checkpoint = canvas.save()
        canvas.translate(0f, shift)
        super.draw(canvas)
        canvas.restoreToCount(checkpoint)
    }
}

internal class ProductIconFrame(context: Context) : FrameLayout(context)

internal class ProductLabel(context: Context) : TextView(context) {
    var isLink = false
    var level: String? = null
    private val ink = ProductInk()

    override fun onDraw(canvas: Canvas) {
        val checkpoint = canvas.save()
        ink.align(this, canvas, level)
        super.onDraw(canvas)
        canvas.restoreToCount(checkpoint)
    }
}

internal open class ProductInkColumn(context: Context) : LinearLayout(context) {
    private val bounds = Rect()

    init {
        orientation = VERTICAL
        clipToPadding = false
    }

    private fun inset(child: View, topEdge: Boolean): Float {
        if (child is ProductGlyphView) return ProductGlyphs.verticalInset(child.name, child.height)
        if (child is android.widget.SeekBar) return (child.height - (child.thumb?.intrinsicHeight ?: child.height)) / 2f
        if (child is ViewGroup && (child.background == null || child is ProductIconFrame)) {
            var space = Float.POSITIVE_INFINITY
            for (i in 0 until child.childCount) {
                val item = child.getChildAt(i)
                if (item.visibility != VISIBLE || item.height == 0) continue
                val offset = if (topEdge) item.top else child.height - item.bottom
                if (offset < space) space = minOf(space, offset + inset(item, topEdge))
            }
            return if (space.isFinite()) space else 0f
        }
        if (child !is TextView) return 0f
        if (child.background != null && (child as? ProductLabel)?.isLink != true) return 0f
        val layout = child.layout ?: return 0f
        val last = layout.lineCount - 1
        if (last < 0 || child.text.isEmpty()) return 0f
        child.paint.getTextBounds(layout.text, 0, layout.getLineVisibleEnd(0), bounds)
        val top = layout.getLineBaseline(0) + bounds.top
        if (last > 0) child.paint.getTextBounds(layout.text, layout.getLineStart(last), layout.getLineVisibleEnd(last), bounds)
        val bottom = layout.getLineBaseline(last) + bounds.bottom
        val icon = child.compoundDrawables[0] as? ProductGlyphDrawable
        val gap = (child.height - maxOf(icon?.inkHeight ?: 0f, (bottom - top).toFloat())) / 2f
        if (last == 0) return gap
        return if (topEdge) kotlin.math.ceil(gap) else kotlin.math.floor(gap)
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        super.onLayout(changed, l, t, r, b)
        if (childCount < 2) return
        val first = getChildAt(0)
        val last = getChildAt(childCount - 1)
        if (first.visibility == GONE || last.visibility == GONE) return
        val above = first.top + inset(first, true)
        val below = height - last.bottom + inset(last, false)
        val shift = kotlin.math.round((below - above) / 2f).toInt()
        if (shift != 0) for (i in 0 until childCount) getChildAt(i).offsetTopAndBottom(shift)
    }
}

internal class ProductInput(context: Context) : android.widget.EditText(context) {
    private val ink = ProductInk()

    override fun onDraw(canvas: Canvas) {
        val checkpoint = canvas.save()
        ink.align(this, canvas)
        super.onDraw(canvas)
        canvas.restoreToCount(checkpoint)
    }
}
