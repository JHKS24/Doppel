package local.androidrelay.companion.product

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Shader
import android.view.ViewGroup

internal class ProductConnectPicture(context: Context, private val theme: ProductTheme) : ViewGroup(context) {
    private val mac = ProductMacPicture(context, theme, ProductMacPicture.Look.STAGE, MAC)
    private val wire = Path().apply {
        moveTo(125f, 141f); lineTo(125f, 168f); cubicTo(125f, 200f, 160f, 206f, 200f, 206f)
        lineTo(262f, 206f); cubicTo(286f, 206f, 297f, 204f, 297f, 192f)
    }
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 3f
        strokeCap = Paint.Cap.ROUND
        color = theme.off
    }
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val sky = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(0f, 68f, 0f, 186f, MacPalette.SKY, floatArrayOf(0f, .6f, 1f), Shader.TileMode.CLAMP)
    }
    private val air = ProductGlyphs.paint(theme.off)
    private var change: ValueAnimator? = null

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        addView(mac)
    }

    var wireless = false
        set(value) {
            if (field == value) return
            field = value
            requestLayout()
            invalidate()
        }

    var connected = false
        set(value) {
            if (field == value) return
            field = value
            change?.cancel()
            val to = if (value) theme.accent else theme.off
            if (!isLaidOut || !ProductMotion.on) { ink.color = to; invalidate(); return }
            change = ValueAnimator.ofArgb(ink.color, to).apply {
                duration = 300
                addUpdateListener { ink.color = it.animatedValue as Int; invalidate() }
                start()
            }
        }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val low = resources.configuration.run { screenHeightDp / fontScale.coerceAtLeast(1f) } < LOW
        val wide = minOf(MeasureSpec.getSize(widthMeasureSpec), theme.dp(if (low) WIDTH / 2 else WIDTH))
        measureChild(mac, widthMeasureSpec, heightMeasureSpec)
        setMeasuredDimension(wide, wide * (if (wireless) WIRELESS else HEIGHT) / WIDTH)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val scale = width.toFloat() / WIDTH
        mac.layout(0, 0, mac.measuredWidth, mac.measuredHeight)
        mac.pivotX = 0f
        mac.pivotY = 0f
        mac.scaleX = scale / theme.px(1f)
        mac.scaleY = mac.scaleX
        mac.translationX = 2 * scale
        mac.translationY = 4 * scale
    }

    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        val scale = width.toFloat() / WIDTH
        canvas.scale(scale, scale)
        if (wireless) {
            air.color = ink.color
            canvas.save()
            canvas.translate(297f - AIR / 2, 34f - AIR / 2)
            ProductGlyphs.draw(canvas, "wifi", air, AIR, AIR, AIR_STROKE)
            canvas.restore()
        } else canvas.drawPath(wire, ink)
        fill.color = if (theme.dark) MacPalette.EDGE_DARK else MacPalette.EDGE_LIGHT
        canvas.drawRoundRect(265f, 63f, 329f, 191f, 14f, 14f, fill)
        fill.color = MacPalette.BEZEL
        canvas.drawRoundRect(266f, 64f, 328f, 190f, 13f, 13f, fill)
        canvas.drawRoundRect(270f, 68f, 324f, 186f, 9f, 9f, sky)
    }

    override fun onDetachedFromWindow() {
        change?.cancel()
        super.onDetachedFromWindow()
    }

    private companion object {
        const val WIDTH = 342
        const val HEIGHT = 216
        const val WIRELESS = 200
        const val AIR = 44f
        const val AIR_STROKE = 1.7f
        const val LOW = 480
        const val MAC = .86f
    }
}
