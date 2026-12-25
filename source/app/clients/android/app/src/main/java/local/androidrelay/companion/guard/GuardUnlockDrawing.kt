package local.androidrelay.companion.guard

import android.graphics.Canvas
import android.graphics.Paint
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.DisplayMetrics
import android.util.TypedValue
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductGlyphs
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductType

class GuardUnlockDrawing(private val metrics: DisplayMetrics) {
    companion object {
        const val TRACK = ProductTheme.GUARD_TRACK
    }

    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val mark = ProductGlyphs.paint(ProductTheme.LIGHT_LABEL)
    private val density get() = metrics.density

    private inner class Label(size: Float) {
        val ink = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, size, metrics)
            typeface = ProductType.face(size, false)
            letterSpacing = ProductType.tracking(size)
            fontFeatureSettings = "tnum"
        }
        private var last: StaticLayout? = null

        fun layout(value: String, width: Float): StaticLayout {
            val space = (width - 32 * density).toInt().coerceAtLeast(1)
            last?.takeIf { it.text == value && it.width == space }?.let { return it }
            return StaticLayout.Builder.obtain(value, 0, value.length, ink, space)
                .setAlignment(Layout.Alignment.ALIGN_CENTER).setIncludePad(false)
                .build().also { last = it }
        }
    }

    private val time = Label(ProductType.FIGURE)
    private val title = Label(ProductType.BODY)
    private val hint = Label(ProductType.VALUE)

    private fun drawLabel(canvas: Canvas, layout: Layout, width: Float, top: Float, color: Int) {
        canvas.save()
        canvas.translate((width - layout.width) / 2f, top)
        layout.paint.color = color
        layout.draw(canvas)
        canvas.restore()
    }

    fun heading(canvas: Canvas, width: Float, height: Float, text: String, clock: String? = null) {
        val name = title.layout(text, width)
        val digits = clock?.let { time.layout(it, width) }
        val gap = if (digits == null) 0f else 12 * density
        val block = name.height + (digits?.height ?: 0) + gap
        val top = (height * .30f - block / 2f).coerceAtLeast(0f)
        if (digits != null) drawLabel(canvas, digits, width, top, ProductTheme.DARK_LABEL)
        drawLabel(canvas, name, width, top + block - name.height, ProductTheme.DARK_SECONDARY)
    }

    fun draw(canvas: Canvas, track: EscapeDrag.Track, progress: Float, completed: Boolean) {
        val d = density
        val x = track.startX + track.distance * progress
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = 4 * d
        paint.color = TRACK
        canvas.drawLine(track.startX, track.y, track.targetX - track.radius - 4 * d, track.y, paint)
        paint.color = if (completed) ProductTheme.DARK_LABEL else ProductTheme.DARK_SECONDARY
        paint.strokeWidth = 2 * d
        canvas.drawCircle(track.targetX, track.y, track.radius + 4 * d, paint)
        paint.style = Paint.Style.FILL
        paint.color = ProductTheme.DARK_LABEL
        canvas.drawCircle(x, track.y, track.radius, paint)
        val size = minOf(track.radius * 1.5f, 36 * d)
        canvas.save()
        canvas.translate(x - size / 2f, track.y - size / 2f)
        ProductGlyphs.draw(canvas, if (completed) "check" else "chev", mark, size, size)
        canvas.restore()
        val width = track.startX + track.targetX
        val label = hint.layout(if (completed) UiText.text("완료") else UiText.text("원을 오른쪽 끝까지 밀기"), width)
        val y = track.y + track.radius + 12 * d
        val top = if (y + label.height + 16 * d <= canvas.height) y else track.y - track.radius - 12 * d - label.height
        drawLabel(canvas, label, width, top, if (completed) ProductTheme.DARK_LABEL else ProductTheme.DARK_SECONDARY)
    }
}
