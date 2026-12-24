package local.androidrelay.companion

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.TypedValue
import android.widget.RemoteViews
import local.androidrelay.companion.product.ProductType
import kotlin.math.ceil
import kotlin.math.roundToInt

internal class QuickShareInk(private val context: Context, val views: RemoteViews, val big: Boolean) {
    private val metrics = context.resources.displayMetrics
    private val paint = TextPaint(Paint.ANTI_ALIAS_FLAG)
    private fun dp(value: Int) = (value * metrics.density).roundToInt()

    private fun label(value: String, size: Float, max: Float, strong: Boolean = false, condensed: Boolean = false): Rect {
        val pixels = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, size, metrics)
        paint.textSize = minOf(pixels, max * metrics.density).roundToInt().toFloat()
        paint.typeface = when {
            strong -> ProductType.face(true)
            condensed -> Typeface.create("sans-serif-condensed", Typeface.NORMAL)
            else -> Typeface.DEFAULT
        }
        val width = ceil(Layout.getDesiredWidth(value, paint)).toInt()
        val lines = StaticLayout.Builder.obtain(value, 0, value.length, paint, width)
            .setIncludePad(false).setUseLineSpacingFromFallbacks(big).build()
        val bounds = Rect()
        val gaps = Rect(width, 0, width, 0)
        for (i in 0 until lines.lineCount) {
            paint.getTextBounds(value, lines.getLineStart(i), lines.getLineVisibleEnd(i), bounds)
            gaps.left = minOf(gaps.left, bounds.left)
            gaps.right = minOf(gaps.right, width - bounds.right)
            if (i == 0) gaps.top = lines.getLineBaseline(i) + bounds.top
            gaps.bottom = lines.height - lines.getLineBaseline(i) - bounds.bottom
        }
        if (condensed) gaps.bottom += (dp(16) - lines.height + 1) / 2
        return gaps
    }

    private fun icon(asset: Int): Rect {
        val size = dp(if (big) 20 else 16)
        return synchronized(icons) {
            icons.getOrPut(asset to size) {
                val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
                val drawable = context.getDrawable(asset)!!
                drawable.setBounds(0, 0, size, size)
                drawable.draw(Canvas(bitmap))
                val pixels = IntArray(size * size)
                bitmap.getPixels(pixels, 0, size, 0, 0, size, size)
                bitmap.recycle()
                val bounds = Rect()
                for (i in pixels.indices) {
                    if (pixels[i] ushr 24 < 32) continue
                    val x = i % size
                    val y = i / size
                    bounds.union(x, y, x + 1, y + 1)
                }
                bounds
            }
        }
    }

    fun status(name: String, detail: String?) {
        val first = if (big) label(name, ProductType.VALUE, Float.MAX_VALUE, strong = true)
            else label(name, ProductType.CAPTION, ProductType.CAPTION, strong = true)
        val last = if (detail == null) first else label(detail, ProductType.CAPTION, if (big) Float.MAX_VALUE else ProductType.CAPTION)
        val delta = if (big) first.top - last.bottom else minOf(first.top, last.top) - minOf(first.bottom, last.bottom)
        val gap = if (big) delta else delta.coerceIn(-dp(1), dp(1))
        views.setViewPadding(R.id.notification_status, 0, maxOf(0, -gap), 0, maxOf(0, gap))
    }

    fun tile(cell: Int, asset: Int, title: String, value: String) {
        val heading = label(title, ProductType.CAPTION, ProductType.BODY, strong = true)
        val state = label(value, ProductType.CAPTION, ProductType.VALUE)
        val dx = ((heading.right - icon(asset).left) / 2f).roundToInt()
        val dy = ((state.bottom - heading.top) / 2f).roundToInt()
        val space = dp(8)
        views.setViewPadding(cell, space + dx, space + dy, space - dx, space - dy)
    }

    private val row by lazy {
        val text = label("H", ProductType.CAPTION, ProductType.CAPTION, condensed = true)
        ((text.bottom - icon(R.drawable.ic_notification_power).top) / 2f).roundToInt()
    }

    fun action(cell: Int, asset: Int, value: String) {
        val dy = if (big) ((label(value, ProductType.CAPTION, ProductType.VALUE).bottom - icon(asset).top) / 2f).roundToInt() else row
        val space = if (big) dp(4) else kotlin.math.abs(dy)
        views.setViewPadding(cell, 0, space + dy, 0, space - dy)
    }

    private companion object {
        val icons = mutableMapOf<Pair<Int, Int>, Rect>()
    }
}
