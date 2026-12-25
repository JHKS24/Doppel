package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.drawable.ShapeDrawable
import android.graphics.drawable.shapes.Shape
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView

internal class ProductLoadChart(context: Context, private val ui: ProductBasicParts, private val picked: (Int?) -> Unit) : LinearLayout(context) {
    class Bar(val share: Float?, val name: String)
    class Data(val bars: List<Bar>, val before: List<Float?>, val top: String, val times: List<String>)

    private val theme = ui.theme
    private val dashes = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = theme.px(1f)
        color = theme.secondary
        pathEffect = DashPathEffect(floatArrayOf(theme.px(4f), theme.px(4f)), 0f)
    }
    private val top = ui.caption("").apply {
        gravity = Gravity.END
        fontFeatureSettings = ProductBasicParts.TABULAR
        setPadding(0, 0, 0, theme.dp(4))
    }
    private val plot = Plot(context)
    private val times = Times(context)
    private var selected: Int? = null

    init {
        orientation = VERTICAL
        addView(top, LayoutParams(-1, -2))
        addView(plot, LayoutParams(-1, theme.dp(PLOT)))
        addView(times, LayoutParams(-1, -2).apply { topMargin = theme.dp(6) })
        plot.touchDelegate = ProductReach(plot, { it.set(0, 0, plot.width, plot.height) }) { (0 until plot.childCount).map(plot::getChildAt) }
    }

    fun previousSample() = ShapeDrawable(object : Shape() {
        override fun draw(canvas: Canvas, paint: Paint) {
            canvas.drawLine(0f, height / 2f, width, height / 2f, paint)
        }
    }).apply {
        paint.set(dashes)
        setBounds(0, 0, theme.dp(20), theme.dp(4))
    }

    fun show(next: Data) {
        selected = null
        top.text = next.top
        plot.removeAllViews()
        next.bars.forEachIndexed { index, bar ->
            plot.addView(BarView(context, bar.share).apply {
                if (bar.share == null) importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO else {
                    contentDescription = bar.name
                    isFocusable = true
                    setOnClickListener { select(if (selected == index) null else index) }
                }
            }, LayoutParams(0, -1, 1f))
        }
        plot.before = next.before
        times.removeAllViews()
        next.times.forEachIndexed { index, words ->
            times.addView(ui.caption(words).apply {
                gravity = when (index) { 0 -> Gravity.START; next.times.lastIndex -> Gravity.END; else -> Gravity.CENTER_HORIZONTAL }
            }, LayoutParams(0, -2, 1f))
        }
    }

    private fun select(index: Int?) {
        selected = index
        for (at in 0 until plot.childCount) (plot.getChildAt(at) as BarView).apply {
            quiet = index != null && at != index
            isSelected = at == index
        }
        picked(index)
    }

    private inner class Times(context: Context) : LinearLayout(context) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val words = (0 until childCount).map { getChildAt(it) as TextView }
            val widest = words.maxOfOrNull { it.paint.measureText(it.text.toString()) } ?: 0f
            val fits = widest <= MeasureSpec.getSize(widthMeasureSpec).toFloat() / maxOf(childCount, 1) - theme.px(8f)
            words.drop(1).dropLast(1).forEach { it.visibility = if (fits) VISIBLE else GONE }
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        }
    }

    private inner class Plot(context: Context) : LinearLayout(context) {
        private val line = Paint().apply { color = theme.border; strokeWidth = theme.px(1f) }
        private val path = Path()
        var before: List<Float?> = emptyList()
            set(value) { field = value; invalidate() }

        init { setWillNotDraw(false) }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            canvas.drawLine(0f, line.strokeWidth / 2, width.toFloat(), line.strokeWidth / 2, line)
            line.color = theme.off
            canvas.drawLine(0f, height - line.strokeWidth / 2, width.toFloat(), height - line.strokeWidth / 2, line)
            line.color = theme.border
        }

        override fun dispatchDraw(canvas: Canvas) {
            super.dispatchDraw(canvas)
            if (before.none { it != null }) return
            path.rewind()
            val slot = width.toFloat() / before.size
            var open = false
            before.forEachIndexed { index, share ->
                if (share == null) { open = false; return@forEachIndexed }
                val y = height - height * share.coerceIn(0f, 1f)
                if (!open) path.moveTo(slot * index, y) else path.lineTo(slot * index, y)
                path.lineTo(slot * (index + 1), y)
                open = true
            }
            canvas.drawPath(path, dashes)
        }
    }

    private inner class BarView(context: Context, private val share: Float?) : View(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val box = RectF()
        var quiet = false
            set(value) { field = value; invalidate() }

        override fun onDraw(canvas: Canvas) {
            val part = share ?: return
            val wide = width * WIDTH
            val tall = maxOf(theme.px(2f), height * part.coerceIn(0f, 1f))
            val round = minOf(theme.px(3f), wide / 2)
            box.set((width - wide) / 2, height - tall, (width + wide) / 2, height + round)
            paint.color = if (quiet) ProductAccent.blend(theme.background, theme.accent, QUIET) else theme.accent
            canvas.save()
            canvas.clipRect(0, 0, width, height)
            canvas.drawRoundRect(box, round, round, paint)
            canvas.restore()
        }

        override fun getAccessibilityClassName() = "android.widget.Button"
    }

    private companion object {
        const val PLOT = 128
        const val WIDTH = .56f
        const val QUIET = .42f
    }
}
