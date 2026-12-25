package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.drawable.Drawable
import android.view.View

internal object ProductGlyphs {
    const val STROKE = 1.5f
    const val STROKE_SMALL = 1.75f
    const val STROKE_CHECK = 2f
    const val STROKE_BOLD = 2.6f
    private const val DOT = 3.2f
    private const val SMALL_DP = 22f

    class Glyph(val name: String, val path: Path, val insetX: Float, val insetY: Float) {
        val filled = name in ProductGlyphData.filled
    }

    private val cache = HashMap<String, Glyph>()

    fun horizontalInset(name: String, size: Int) = glyph(name).insetX * size / 24f
    fun verticalInset(name: String, size: Int) = glyph(name).insetY * size / 24f

    fun stroke(name: String, sizeDp: Float) = when {
        name == "more" -> DOT
        name == "check" -> STROKE_CHECK
        sizeDp < SMALL_DP -> STROKE_SMALL
        else -> STROKE
    }

    @Synchronized fun glyph(name: String): Glyph = cache.getOrPut(name) {
        val path = SvgPath.parse(ProductGlyphData.paths[name] ?: error("GLYPH $name"))
        val points = path.approximate(.02f)
        val steps = points.indices.step(3)
        val left = steps.minOf { points[it + 1] }
        val right = steps.maxOf { points[it + 1] }
        val top = steps.minOf { points[it + 2] }
        val bottom = steps.maxOf { points[it + 2] }
        path.offset(12f - (left + right) / 2f, 12f - (top + bottom) / 2f)
        Glyph(name, path, (24f - right + left - STROKE) / 2f, (24f - bottom + top - STROKE) / 2f)
    }

    fun draw(canvas: Canvas, name: String, paint: Paint, width: Float, height: Float, stroke: Float = STROKE) {
        val glyph = glyph(name)
        val scale = minOf(width, height) / 24f
        canvas.save()
        canvas.translate((width - 24f * scale) / 2f, (height - 24f * scale) / 2f)
        canvas.scale(scale, scale)
        paint.style = if (glyph.filled) Paint.Style.FILL_AND_STROKE else Paint.Style.STROKE
        paint.strokeWidth = stroke
        canvas.drawPath(glyph.path, paint)
        canvas.restore()
    }

    fun paint(color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
}

internal class ProductGlyphDrawable(private val name: String, color: Int, size: Int, density: Float) : Drawable() {
    private val paint = ProductGlyphs.paint(color)
    private val stroke = ProductGlyphs.stroke(name, size / density)
    val insetX = ProductGlyphs.horizontalInset(name, size)
    val inkHeight = size - 2 * ProductGlyphs.verticalInset(name, size)
    var dx = 0f
    var dy = 0f

    init { setBounds(0, 0, size, size) }

    override fun draw(canvas: Canvas) {
        canvas.save()
        canvas.translate(bounds.left + dx, bounds.top + dy)
        ProductGlyphs.draw(canvas, name, paint, bounds.width().toFloat(), bounds.height().toFloat(), stroke)
        canvas.restore()
    }

    override fun setAlpha(alpha: Int) { paint.alpha = alpha; invalidateSelf() }
    override fun setColorFilter(filter: ColorFilter?) { paint.colorFilter = filter; invalidateSelf() }
    @Deprecated("Deprecated in Android")
    override fun getOpacity() = PixelFormat.TRANSLUCENT
}

internal class ProductGlyphView(context: Context, name: String, tint: Int, private val stroke: Float? = null) : View(context) {
    var name = name
        set(value) { if (field != value) { field = value; invalidate() } }

    var color: Int = tint
        set(value) { if (field != value) { field = value; invalidate() } }

    private val paint = ProductGlyphs.paint(tint)

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    override fun onDraw(canvas: Canvas) {
        paint.color = color
        val size = minOf(width, height) / resources.displayMetrics.density
        ProductGlyphs.draw(canvas, name, paint, width.toFloat(), height.toFloat(), stroke ?: ProductGlyphs.stroke(name, size))
    }
}
