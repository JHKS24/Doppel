package local.androidrelay.companion.product

import android.content.Context
import android.view.View
import android.view.ViewGroup

internal class ProductEqualRow(
    context: Context,
    private val gap: Int,
    private val lineGap: Int,
    private val grid: Boolean = false,
) : ViewGroup(context) {
    private var columns = 1

    private fun shown() = (0 until childCount).map(::getChildAt).filter { it.visibility != View.GONE }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val available = MeasureSpec.getSize(widthMeasureSpec)
        val shown = shown()
        val unspecified = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        shown.forEach { it.measure(unspecified, unspecified) }
        columns = if (MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.UNSPECIFIED) shown.size.coerceAtLeast(1)
        else columns(shown.map { it.measuredWidth }, available, gap, grid)
        val share = if (columns == 1) available else shareWidth(available, columns, gap)
        var height = 0
        shown.chunked(columns).forEachIndexed { line, cells ->
            cells.forEach { it.measure(MeasureSpec.makeMeasureSpec(share, MeasureSpec.EXACTLY), unspecified) }
            val tallest = cells.maxOf { it.measuredHeight }
            cells.forEach { it.measure(MeasureSpec.makeMeasureSpec(share, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(tallest, MeasureSpec.EXACTLY)) }
            height += tallest + if (line > 0) lineGap else 0
        }
        setMeasuredDimension(available, resolveSize(height, heightMeasureSpec))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        var y = 0
        shown().chunked(columns).forEach { cells ->
            var x = 0
            cells.forEach { child ->
                child.layout(x, y, x + child.measuredWidth, y + child.measuredHeight)
                x += child.measuredWidth + gap
            }
            y += cells.maxOf { it.measuredHeight } + lineGap
        }
    }

    companion object {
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
