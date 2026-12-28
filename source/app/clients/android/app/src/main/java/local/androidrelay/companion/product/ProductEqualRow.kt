package local.androidrelay.companion.product

import android.content.Context
import android.view.View
import android.view.ViewGroup

internal open class ProductEqualRow(
    context: Context,
    private val gap: Int,
    private val lineGap: Int,
    private val grid: Boolean = false,
    private val actionIndent: Int? = null,
) : ViewGroup(context) {
    private var rows = emptyList<List<View>>()
    private var indent = 0

    private fun shown() = (0 until childCount).map(::getChildAt).filter { it.visibility != View.GONE }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val shown = shown()
        val unspecified = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        shown.forEach { it.measure(unspecified, unspecified) }
        val widths = shown.map { it.measuredWidth }
        val natural = (widths.maxOrNull() ?: 0) * shown.size + (shown.size - 1).coerceAtLeast(0) * gap
        val available = resolveSize(natural + (actionIndent ?: 0), widthMeasureSpec)
        val columns = columns(widths, available, gap, grid)
        rows = if (actionIndent == null) shown.chunked(columns)
            else actionLines(widths, available, gap).map { shown.subList(it.first, it.last + 1) }
        indent = actionIndent?.takeIf { inset ->
            rows.all { cells -> cells.all { it.measuredWidth <= shareWidth(available - inset, cells.size, gap) } }
        } ?: 0
        var height = 0
        rows.forEachIndexed { line, cells ->
            val share = shareWidth(available - indent, if (actionIndent == null) columns else cells.size, gap)
            cells.forEach { it.measure(MeasureSpec.makeMeasureSpec(share, MeasureSpec.EXACTLY), unspecified) }
            val tallest = cells.maxOf { it.measuredHeight }
            cells.forEach { it.measure(MeasureSpec.makeMeasureSpec(share, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(tallest, MeasureSpec.EXACTLY)) }
            height += tallest + if (line > 0) lineGap else 0
        }
        setMeasuredDimension(available, resolveSize(height, heightMeasureSpec))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        var y = 0
        rows.forEach { cells ->
            val occupied = cells.sumOf { it.measuredWidth } + (cells.size - 1) * gap
            val start = if (layoutDirection == LAYOUT_DIRECTION_RTL) 0 else indent
            var x = start + (r - l - indent - occupied) / 2
            cells.forEach { child ->
                child.layout(x, y, x + child.measuredWidth, y + child.measuredHeight)
                x += child.measuredWidth + gap
            }
            y += cells.maxOf { it.measuredHeight } + lineGap
        }
    }

    companion object {
        fun actionLines(widths: List<Int>, available: Int, gap: Int): List<IntRange> {
            val lines = mutableListOf<IntRange>()
            var end = widths.size
            while (end > 0) {
                var start = end - 1
                var widest = widths[start]
                while (start > 0) {
                    widest = maxOf(widest, widths[start - 1])
                    if (widest > shareWidth(available, end - start + 1, gap)) break
                    start--
                }
                lines.add(start until end)
                end = start
            }
            return lines.asReversed()
        }

        fun shareWidth(available: Int, count: Int, gap: Int): Int =
            if (count <= 0) 0 else ((available - gap * (count - 1)) / count).coerceAtLeast(0)

        fun fitsInOneLine(naturalWidths: List<Int>, available: Int, gap: Int): Boolean =
            naturalWidths.isEmpty() || naturalWidths.max() <= shareWidth(available, naturalWidths.size, gap)

        fun columns(naturalWidths: List<Int>, available: Int, gap: Int, grid: Boolean): Int {
            val count = naturalWidths.size
            if (count == 0 || fitsInOneLine(naturalWidths, available, gap)) return count.coerceAtLeast(1)
            if (!grid) return 1
            val widest = naturalWidths.max()
            val most = (count - 1 downTo 1).firstOrNull { widest <= shareWidth(available, it, gap) } ?: return 1
            val lines = (count + most - 1) / most
            return (count + lines - 1) / lines
        }
    }
}
