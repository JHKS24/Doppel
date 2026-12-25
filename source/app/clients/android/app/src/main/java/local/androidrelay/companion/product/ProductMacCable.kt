package local.androidrelay.companion.product

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.Shader
import android.view.View
import android.widget.FrameLayout

internal class ProductMacCable(context: Context, private val theme: ProductTheme) : FrameLayout(context) {
    enum class Power {
        NONE, PLUGGED, CHARGING;

        companion object {
            fun of(battery: MacBatteryState?, kind: MacKind) = when {
                kind != MacKind.LAPTOP || battery?.percent == null -> NONE
                battery.charging -> CHARGING
                battery.externalPower -> PLUGGED
                else -> NONE
            }
        }
    }

    private val eye = MacEye()
    private val spring = ProductSpring(SLIDE)
    private val run = ProductSpringRun(this, spring, ::draw)
    private val shape = Path()
    private val shade = stroke(MacPalette.CORD_SHADOW, 4f)
    private val strands = listOf(stroke(MacPalette.CORD, 3.2f) to .3f, stroke(MacPalette.CORD_LIGHT, 1.7f) to -.3f, stroke(MacPalette.CORD_SHINE, .6f) to -.7f)
    private val plug = fading(Paint(Paint.ANTI_ALIAS_FLAG), MacPalette.PLUG)
    private val above = fading(Paint(Paint.ANTI_ALIAS_FLAG), MacPalette.PLUG_TOP)
    private val wire = object : View(context) {
        override fun onDraw(canvas: Canvas) {
            if (spring.at <= HIDDEN) return
            canvas.scale(theme.px(1f), theme.px(1f))
            val end = end()
            canvas.drawPath(cord(end, 1.6f, 0f), shade)
            strands.forEach { (paint, down) -> canvas.drawPath(cord(end, down, null), paint) }
            head(canvas, end)
        }
    }
    private val light = Paint(Paint.ANTI_ALIAS_FLAG)
    private val halo = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(0f, 0f, HALO, theme.warning, theme.warning and 0xFFFFFF, Shader.TileMode.CLAMP)
        alpha = 87
    }
    private val lamp = object : View(context) {
        override fun onDraw(canvas: Canvas) {
            if (spring.at <= THERE || power == Power.NONE) return
            canvas.scale(theme.px(1f), theme.px(1f))
            val end = end()
            if (power == Power.CHARGING) {
                eye.put(end - 7f, 0f, 40f)
                canvas.save()
                canvas.translate(eye.x, eye.y)
                canvas.scale(1f, .3f)
                canvas.drawCircle(0f, 0f, HALO, halo)
                canvas.restore()
            }
            eye.put(end - 6f, 6.3f, 31f)
            light.color = if (power == Power.CHARGING) theme.warning else theme.secondary
            canvas.drawOval(eye.x - 1.5f, eye.y - 1.1f, eye.x + 1.5f, eye.y + 1.1f, light)
        }
    }
    private val breathe = ValueAnimator.ofFloat(1f, LOW, 1f).apply {
        duration = BREATH_MS
        repeatCount = ValueAnimator.INFINITE
        addUpdateListener { lamp.alpha = it.animatedValue as Float }
    }
    private var front = false
    var power = Power.NONE
        private set

    init {
        clipChildren = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        addView(wire, LayoutParams(-1, -1))
        addView(lamp, LayoutParams(-1, -1))
    }

    fun show(next: Power, smooth: Boolean = true) {
        if (next == power) return
        power = next
        run.to(if (next == Power.NONE) 0f else 1f, SLIDE, smooth)
        draw()
        blink()
    }

    fun look(shut: Float) {
        eye.look(shut)
        draw()
    }

    fun front(on: Boolean) {
        front = on
        blink()
    }

    override fun onVisibilityAggregated(visible: Boolean) {
        super.onVisibilityAggregated(visible)
        blink()
    }

    override fun onDetachedFromWindow() {
        run.jump(spring.goal)
        super.onDetachedFromWindow()
    }

    private fun draw() {
        wire.invalidate()
        lamp.invalidate()
    }

    private fun end() = SOCKET - (1f - spring.at) * AWAY

    private fun cord(end: Float, down: Float, floor: Float?): Path {
        shape.rewind()
        for (step in 0..STEPS) {
            val at = step / STEPS.toFloat()
            val back = 1f - at
            val near = floatArrayOf(back * back * back, 3f * back * back * at, 3f * back * at * at, at * at * at)
            fun mix(a: Float, b: Float, c: Float, d: Float) = near[0] * a + near[1] * b + near[2] * c + near[3] * d
            eye.put(mix(end - 13f, end - 34f, end - 44f, end - 150f), floor ?: mix(3.6f, 3.2f, 1.5f, 1.5f), mix(31f, 31f, 72f, 80f))
            if (step == 0) shape.moveTo(eye.x, eye.y + down) else shape.lineTo(eye.x, eye.y + down)
        }
        return shape
    }

    private fun head(canvas: Canvas, end: Float) {
        canvas.drawPath(plate(end, 40f, 1.3f, 40f, 6.3f), plug)
        canvas.drawPath(plate(end, 22f, 6.3f, 40f, 6.3f), above)
    }

    private fun plate(end: Float, far: Float, low: Float, near: Float, high: Float): Path {
        shape.rewind()
        eye.put(end - 13f, low, far); shape.moveTo(eye.x, eye.y)
        eye.put(end + 3f, low, far); shape.lineTo(eye.x, eye.y)
        eye.put(end + 3f, high, near); shape.lineTo(eye.x, eye.y)
        eye.put(end - 13f, high, near); shape.lineTo(eye.x, eye.y)
        shape.close()
        return shape
    }

    private fun stroke(color: Int, wide: Float) = fading(Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = wide
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }, color)

    private fun fading(paint: Paint, color: Int) = paint.apply {
        shader = LinearGradient(LEFT, 0f, LEFT + FADE, 0f, color and 0xFFFFFF, color, Shader.TileMode.CLAMP)
    }

    private fun blink() {
        val on = front && power == Power.CHARGING && isShown && ProductMotion.on
        if (on == breathe.isStarted) return
        if (on) breathe.start() else {
            breathe.cancel()
            lamp.alpha = 1f
        }
    }

    private companion object {
        const val LEFT = -52f
        const val FADE = 34f
        const val SOCKET = -117f
        const val AWAY = 96f
        const val SLIDE = 13f
        const val HALO = 20f
        const val STEPS = 26
        const val HIDDEN = .004f
        const val THERE = .96f
        const val LOW = .45f
        const val BREATH_MS = 2_400L
    }
}
