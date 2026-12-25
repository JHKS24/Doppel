package local.androidrelay.companion.product

import android.animation.ValueAnimator
import android.app.Activity
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.view.animation.LinearInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import local.androidrelay.companion.UiText

internal object MacRingBeat {
    const val EVERY_MS = 1_600L
    private const val LEAST = .1f
    private val shakes = listOf(0f to 0f, .03f to -1f, .09f to 1f, .15f to -1f, .21f to 1f, .27f to -1f, .34f to 0f, 1f to 0f)
    private val beats = listOf(0f to 0f, .1f to 1f, .26f to 1f, .4f to 0f, 1f to 0f)
    private val swells = listOf(0f to LEAST, .14f to 1f, .55f to LEAST, 1f to LEAST)

    fun shake(at: Float) = along(shakes, at)

    fun beat(at: Float) = along(beats, at)

    fun swell(at: Float, line: Int) = along(swells, (at - line * .08125f + 1f) % 1f)

    private fun along(stops: List<Pair<Float, Float>>, at: Float): Float {
        val next = stops.indexOfFirst { it.first >= at }.coerceAtLeast(1)
        val (from, low) = stops[next - 1]
        val (to, high) = stops[next]
        val part = (at - from) / (to - from)
        return low + (high - low) * part * part * (3f - 2f * part)
    }
}

internal class ProductMacWaves(context: Context, private val theme: ProductTheme) : View(context) {
    private val lines = listOf(floatArrayOf(14f, 42f, 30f, 36f), floatArrayOf(26f, 30f, 50f, 60f), floatArrayOf(38f, 18f, 70f, 84f)).map { (x, y, round, tall) ->
        SvgPath.parse("M$x $y A$round $round 0 0 1 $x ${y + tall}")
    }
    private val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 3f
        strokeCap = Paint.Cap.ROUND
        color = theme.link
    }
    private var top = HIGH
    private var time = 0f

    init {
        visibility = INVISIBLE
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    fun low(on: Boolean) {
        top = if (on) LOW else HIGH
        invalidate()
    }

    fun at(time: Float?) {
        this.time = time ?: STILL
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        canvas.scale(theme.px(1f), theme.px(1f))
        lines.forEachIndexed { index, line ->
            ink.alpha = ((if (time == STILL) .8f else MacRingBeat.swell(time, index)) * 255f).toInt()
            canvas.save()
            canvas.translate(RIGHT, top)
            canvas.drawPath(line, ink)
            canvas.restore()
            canvas.save()
            canvas.translate(2f * MacEye.MIDDLE - RIGHT, top)
            canvas.scale(-1f, 1f)
            canvas.drawPath(line, ink)
            canvas.restore()
        }
    }

    private companion object {
        const val RIGHT = 270f
        const val HIGH = 17f
        const val LOW = 47f
        const val STILL = -1f
    }
}

internal class ProductMacBody(context: Context, private val theme: ProductTheme) : FrameLayout(context) {
    var shake = 0f
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }

    init { clipChildren = false }

    override fun dispatchDraw(canvas: Canvas) {
        canvas.save()
        canvas.translate(theme.px(1f) * shake, 0f)
        canvas.rotate(TURN * shake, theme.px(MacEye.MIDDLE), theme.px(MacEye.FLOOR))
        super.dispatchDraw(canvas)
        canvas.restore()
    }

    private companion object { const val TURN = 1.3f }
}

internal class ProductMacHere(activity: Activity, ui: ProductBasicParts) : LinearLayout(activity) {
    private val speaker = ProductGlyphView(activity, "speaker", MacPalette.ON_VEIL)

    init {
        val theme = ui.theme
        orientation = VERTICAL
        gravity = Gravity.CENTER
        setBackgroundColor(theme.accent)
        setPadding(0, 0, 0, theme.dp(44))
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        addView(speaker, LayoutParams(theme.dp(30), theme.dp(30)))
        addView(ui.text(UiText.text("여기 있어요"), ProductType.BODY, MacPalette.ON_VEIL, strong = true), LayoutParams(-2, -2).apply { topMargin = theme.dp(6) })
    }

    fun beat(by: Float) {
        speaker.scaleX = 1f + .16f * by
        speaker.scaleY = speaker.scaleX
    }

    override fun notifySubtreeAccessibilityStateChanged(child: View, source: View, changeType: Int) = Unit

    fun appear() {
        if (!ProductMotion.on) return
        for (at in 0 until childCount) getChildAt(at).apply { alpha = 0f; animate().alpha(1f).setDuration(ProductMotion.SHORT_MS).start() }
    }
}

internal class ProductMacHush(activity: Activity, ui: ProductBasicParts) : FrameLayout(activity) {
    private val theme = ui.theme
    private val label = ui.text("", ProductType.VALUE, theme.accent, strong = true).apply {
        gravity = Gravity.CENTER
        minHeight = theme.dp(36)
        setPadding(theme.dp(18), 0, theme.dp(18), 0)
        isDuplicateParentStateEnabled = true
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private var dark: Boolean? = null
    private var on = false

    init {
        minimumWidth = theme.dp(140)
        minimumHeight = theme.dp(48)
        visibility = GONE
        isFocusable = true
        addView(label, LayoutParams(-2, -2, Gravity.CENTER))
    }

    fun show(words: String, shut: Boolean, run: () -> Unit) {
        if (label.text.toString() != words) label.text = words
        contentDescription = words
        setOnClickListener { run() }
        if (dark != shut) {
            label.background = theme.ripple(if (shut) MacPalette.BUTTON_WORDS else MacPalette.ON_VEIL, 18)
            label.setTextColor(if (shut) MacPalette.BUTTON else theme.accent)
        }
        val down = theme.px(if (shut) SHUT else OPEN)
        val moves = dark != null && on && ProductMotion.on && isLaidOut
        dark = shut
        animate().cancel()
        if (on && !moves) translationY = down
        if (!on) {
            on = true
            visibility = VISIBLE
            translationY = down
            alpha = 0f
            scaleX = SMALL
            scaleY = SMALL
        }
        if (!ProductMotion.on) { alpha = 1f; scaleX = 1f; scaleY = 1f; translationY = down; return }
        animate().alpha(1f).scaleX(1f).scaleY(1f).translationY(down).setInterpolator(ProductMotion.curve).setDuration(SHOW_MS).start()
    }

    fun hide() {
        if (!on) return
        on = false
        setOnClickListener(null)
        isClickable = false
        animate().cancel()
        if (!ProductMotion.on) { visibility = GONE; return }
        animate().alpha(0f).setDuration(HIDE_MS).withEndAction { if (!on) visibility = GONE }.start()
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.className = "android.widget.Button"
    }

    private companion object {
        const val OPEN = 97f
        const val SHUT = 77f
        const val SMALL = .9f
        const val SHOW_MS = 220L
        const val HIDE_MS = 120L
    }
}

internal class ProductMacRing(private val stage: View, private val body: ProductMacBody, private val here: ProductMacHere, private val waves: ProductMacWaves) {
    private val time = ValueAnimator.ofFloat(0f, 1f).apply {
        duration = MacRingBeat.EVERY_MS
        repeatCount = ValueAnimator.INFINITE
        interpolator = LinearInterpolator()
        addUpdateListener { step(it.animatedFraction) }
    }
    private var front = false
    private var on = false
    private var last = 1f

    init {
        stage.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) = run()
            override fun onViewDetachedFromWindow(view: View) = rest()
        })
    }

    fun on(on: Boolean) {
        if (this.on == on) return
        this.on = on
        waves.visibility = if (on) View.VISIBLE else View.INVISIBLE
        run()
    }

    fun front(on: Boolean) {
        front = on
        run()
    }

    private fun run() {
        if (!on || !front || !ProductMotion.on || !stage.isAttachedToWindow) return rest()
        if (time.isStarted) return
        last = 1f
        time.start()
    }

    private fun step(at: Float) {
        if (at < last) stage.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        last = at
        body.shake = MacRingBeat.shake(at)
        here.beat(MacRingBeat.beat(at))
        waves.at(at)
    }

    private fun rest() {
        time.cancel()
        body.shake = 0f
        here.beat(0f)
        waves.at(null)
    }
}
