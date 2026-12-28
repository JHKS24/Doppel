package local.androidrelay.companion.product.v4

import android.animation.ObjectAnimator
import android.animation.StateListAnimator
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.Shader
import android.graphics.drawable.ColorDrawable
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.view.ViewOutlineProvider
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.animation.PathInterpolator
import android.widget.FrameLayout
import android.widget.SeekBar
import local.androidrelay.companion.product.ProductEqualRow
import local.androidrelay.companion.product.ProductGlyphs
import local.androidrelay.companion.product.ProductMotion
import local.androidrelay.companion.product.ProductPlayerLook
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductType
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal fun between(from: Float, to: Float, share: Float) = from + (to - from) * share

private fun follow(ms: Long, curve: PathInterpolator, step: (Float) -> Unit) = ValueAnimator.ofFloat(0f, 1f).apply {
    duration = ms
    interpolator = curve
    addUpdateListener { step(it.animatedValue as Float) }
}

internal class V4PlayerGround(context: Context, private val look: ProductPlayerLook) : View(context) {
    private val mix = V4Tint(look)
    private val base = Paint(Paint.DITHER_FLAG)
    private val next = Paint(Paint.DITHER_FLAG)
    private var tint = look.ground
    private var last = tint
    private var share = 1f
    private val fade = follow(FADE_MS, ProductMotion.curve) { share = it; invalidate() }

    fun show(color: Int, calm: Boolean) {
        if (color == tint) return
        last = if (calm) tint else color
        tint = color
        shade()
        fade.cancel()
        share = if (calm) 0f else 1f
        if (calm) fade.start() else invalidate()
    }

    private fun shade() {
        if (height == 0) return
        base.shader = gradient(last)
        next.shader = gradient(tint)
    }

    private fun gradient(color: Int) = LinearGradient(0f, 0f, 0f, height * DEEP, mix.on(color), look.ground, Shader.TileMode.CLAMP)

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) = shade()

    override fun onDraw(canvas: Canvas) {
        if (share < 1f) canvas.drawPaint(base)
        next.alpha = (share * 255).roundToInt()
        canvas.drawPaint(next)
    }

    private companion object {
        const val DEEP = .74f
        const val FADE_MS = 420L
    }
}

internal class V4CoverView(context: Context, private val theme: ProductTheme) : View(context) {
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
    private val glyph = ProductGlyphs.paint(theme.link)
    private val initial = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = theme.link
        textAlign = Paint.Align.CENTER
        typeface = ProductType.face(true)
    }
    private val fit = Matrix()
    var letter: String? = null
        set(value) {
            if (field == value) return
            field = value
            invalidate()
        }
    private var picture: Bitmap? = null
    private var last: Bitmap? = null
    private var bare = 1f
    private var share = 1f
    private var fromWide = 0f
    private var fromTall = 0f
    private var toWide = 0f
    private var toTall = 0f
    private var opened = 1f
    private var round = 0f
    private var quiet = 0f
    private val fade = follow(FADE_MS, ProductMotion.curve) {
        share = it
        if (it == 1f) last = null
        invalidateOutline()
        invalidate()
    }
    private var rest: ValueAnimator? = null
    val wide get() = between(fromWide, toWide, share)
    val tall get() = between(fromTall, toTall, share)
    val film get() = toWide > toTall
    val empty get() = picture == null
    var still = false
        private set

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) {
                val side = min(wide, tall)
                val across = between(side, wide, opened) / 2
                val down = between(side, tall, opened) / 2
                outline.setRoundRect((view.width / 2f - across).roundToInt(), (view.height / 2f - down).roundToInt(),
                    (view.width / 2f + across).roundToInt(), (view.height / 2f + down).roundToInt(), round)
            }
        }
    }

    fun show(cover: Bitmap?, width: Float, height: Float, calm: Boolean) {
        if (cover === picture && width == toWide && height == toTall) return
        val from = wide
        val fromHigh = tall
        last = picture
        picture = cover
        cover?.setHasMipMap(true)
        fade.cancel()
        toWide = width
        toTall = height
        if (!calm || from == 0f) {
            last = null
            share = 1f
            fromWide = width
            fromTall = height
        } else {
            fromWide = from
            fromTall = fromHigh
            share = 0f
            fade.start()
        }
        invalidateOutline()
        invalidate()
    }

    fun rest(on: Boolean, calm: Boolean) {
        if (still == on) return
        still = on
        rest?.cancel()
        val from = quiet
        val to = if (on) 1f else 0f
        if (!calm) return sit(to)
        rest = follow(REST_MS, settle) { sit(between(from, to, it)) }.apply { start() }
    }

    private fun sit(value: Float) {
        quiet = value
        scale()
    }

    private fun scale() {
        val size = if (film) 1f else 1f - RESTED * quiet * ((opened - CALM) / (1f - CALM)).coerceIn(0f, 1f)
        scaleX = size
        scaleY = size
    }

    fun open(share: Float, radius: Float) {
        opened = share
        round = radius
        val seen = if (picture == null && last == null) (share * 4).coerceIn(0f, 1f) else 1f
        if (seen != bare) {
            bare = seen
            invalidate()
        }
        scale()
        invalidateOutline()
    }

    override fun onDraw(canvas: Canvas) {
        val old = last
        val now = picture
        if (now == null || share < 1f && old == null) plain(canvas)
        if (old != null) draw(canvas, old, 1f)
        if (now != null) draw(canvas, now, if (last == null && share == 1f) 1f else share)
    }

    private fun plain(canvas: Canvas) {
        paint.color = theme.withAlpha(theme.pick, (bare * 255).roundToInt())
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
        val size = min(toWide, toTall) * GLYPH
        val letter = letter
        if (letter != null) {
            initial.textSize = size * LETTER
            canvas.drawText(letter, width / 2f, height / 2f - (initial.ascent() + initial.descent()) / 2, initial)
            return
        }
        canvas.save()
        canvas.translate((width - size) / 2, (height - size) / 2)
        ProductGlyphs.draw(canvas, "music", glyph, size, size)
        canvas.restore()
    }

    private fun draw(canvas: Canvas, picture: Bitmap, alpha: Float) {
        val scale = max(wide / picture.width, tall / picture.height)
        fit.setScale(scale, scale)
        fit.postTranslate((width - picture.width * scale) / 2, (height - picture.height * scale) / 2)
        paint.alpha = (alpha * 255).roundToInt()
        canvas.drawBitmap(picture, fit, paint)
    }

    companion object {
        const val GLYPH = .3f
        private const val LETTER = 1.3f
        private const val RESTED = .13f
        private const val CALM = .8f
        private const val FADE_MS = 300L
        private const val REST_MS = 420L
        private val settle = PathInterpolator(.3f, 1.25f, .4f, 1f)
    }
}

internal class V4CoverRail(context: Context, private val theme: ProductTheme) : FrameLayout(context) {
    private var now = V4CoverView(context, theme)
    private var other = V4CoverView(context, theme).apply { visibility = INVISIBLE }
    private var nowAt = 0f
    private var otherAt = 0f
    private var shift = 0f
    private var move: ValueAnimator? = null
    private var turned = 0
    private var side = 0f
    private var lifted = false
    private val step get() = max(side + theme.px(APART), (width + side) / 2 + theme.px(EDGE))
    val showing get() = now

    init {
        clipChildren = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        addView(other, LayoutParams(-1, -1))
        addView(now, LayoutParams(-1, -1))
    }

    fun room(side: Float) { this.side = side }

    fun open(share: Float, radius: Float) {
        now.open(share, radius)
        if (other.visibility == VISIBLE) other.open(1f, radius)
        val up = share > FULL
        if (up == lifted) return
        lifted = up
        now.animate().translationZ(if (up) theme.px(LIFT) else 0f).setDuration(LIFT_MS).start()
    }

    fun grab(): Float {
        if (nowAt != 0f) move?.end() else move?.cancel()
        return shift
    }

    fun drag(by: Float) = place(by)

    fun home() = slide(BACK_MS, ProductMotion.curve, 0f)

    fun turn(way: Int, keep: Boolean = false) {
        move?.end()
        val gone = now
        now = other
        other = gone
        turned = if (keep) 0 else way
        nowAt = way * step
        otherAt = 0f
        if (!keep) {
            now.letter = gone.letter
            now.show(null, side, side, false)
        }
        now.rest(gone.still, false)
        now.open(1f, theme.px(ROUND))
        now.translationZ = theme.px(LIFT)
        now.visibility = VISIBLE
        place(shift)
        slide(TURN_MS, across, -nowAt)
    }

    fun undo() {
        if (turned != 0) turn(-turned, true)
    }

    fun settled() { turned = 0 }

    private fun slide(ms: Long, curve: PathInterpolator, to: Float) {
        move?.cancel()
        val from = shift
        move = follow(ms, curve) {
            place(between(from, to, it))
            if (it == 1f) rest()
        }.apply { start() }
    }

    private fun rest() {
        if (nowAt != 0f) other.visibility = INVISIBLE
        nowAt = 0f
        place(0f)
    }

    private fun place(by: Float) {
        shift = by
        now.translationX = nowAt + by
        other.translationX = otherAt + by
    }

    companion object {
        const val ROUND = 14f
        private const val APART = 46f
        private const val EDGE = 8f
        private const val LIFT = 14f
        private const val FULL = .985f
        private const val LIFT_MS = 180L
        private const val BACK_MS = 220L
        private const val TURN_MS = 300L
        private val across = PathInterpolator(.25f, .75f, .25f, 1f)
    }
}

internal class V4SeekLine(context: Context, private val theme: ProductTheme) : SeekBar(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val knob = theme.px(KNOB)
    private var thick = 0f
    private var held = false
    private var swell: ValueAnimator? = null
    var cut = false
        private set
    var step: (Int) -> Unit = {}
    var spoken: () -> CharSequence = { "" }
    private var telling = false

    init {
        max = 1
        background = null
        progressDrawable = ColorDrawable(0)
        thumb = ColorDrawable(0)
        splitTrack = false
        setPadding(0, 0, 0, 0)
    }

    fun show(seconds: Double, length: Double) {
        val whole = (length * PARTS).roundToInt().coerceAtLeast(1)
        if (max != whole) {
            max = whole
            keyProgressIncrement = V4Jump.SPOKEN_STEP * PARTS
        }
        progress = (seconds * PARTS).roundToInt()
    }

    val seconds get() = progress / PARTS.toDouble()

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(getDefaultSize(suggestedMinimumWidth, widthMeasureSpec), resolveSize(theme.dp(ProductTheme.MIN_TARGET_DP), heightMeasureSpec))

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        if (changed) systemGestureExclusionRects = listOf(android.graphics.Rect(0, 0, width, height))
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> { cut = false; hold(true) }
            MotionEvent.ACTION_UP -> hold(false)
            MotionEvent.ACTION_CANCEL -> { cut = true; hold(false) }
        }
        return super.onTouchEvent(event)
    }

    private fun hold(on: Boolean) {
        if (held == on) return
        held = on
        swell?.cancel()
        val from = thick
        val to = if (on) 1f else 0f
        swell = follow(SWELL_MS, ProductMotion.curve) { thick = between(from, to, it); invalidate() }.apply { start() }
    }

    override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
        val by = when (action) {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> V4Jump.SPOKEN_STEP
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> -V4Jump.SPOKEN_STEP
            else -> return super.performAccessibilityAction(action, arguments)
        }
        if (!isEnabled) return false
        step(by)
        telling = true
        sendAccessibilityEvent(AccessibilityEvent.TYPE_VIEW_SELECTED)
        telling = false
        return true
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        if (android.os.Build.VERSION.SDK_INT >= 30) info.stateDescription = spoken() else info.text = spoken()
    }

    override fun onInitializeAccessibilityEvent(event: AccessibilityEvent) {
        super.onInitializeAccessibilityEvent(event)
        if (telling) event.text.add(spoken())
    }

    override fun sendAccessibilityEventUnchecked(event: AccessibilityEvent) {
        val moved = event.eventType == AccessibilityEvent.TYPE_VIEW_SELECTED || event.eventType == AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
        if (telling || held || !moved) super.sendAccessibilityEventUnchecked(event)
    }

    override fun sendAccessibilityEvent(type: Int) {
        if (telling || held || type != AccessibilityEvent.TYPE_VIEW_SELECTED) super.sendAccessibilityEvent(type)
    }

    override fun onDraw(canvas: Canvas) {
        val middle = height / 2f
        val half = theme.px(between(LINE, HELD, thick)) / 2
        val at = width * (progress / max.toFloat())
        paint.color = theme.player.track
        canvas.drawRoundRect(0f, middle - half, width.toFloat(), middle + half, half, half, paint)
        paint.color = theme.label
        canvas.drawRoundRect(0f, middle - half, at, middle + half, half, half, paint)
        val radius = knob * between(1f, SWOLLEN, thick)
        canvas.drawCircle(at, middle, radius, paint)
        if (!isFocused) return
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = theme.px(ProductTheme.FOCUS_STROKE_DP.toFloat())
        paint.color = theme.focus
        canvas.drawCircle(at, middle, radius + paint.strokeWidth, paint)
        paint.style = Paint.Style.FILL
    }

    private companion object {
        const val PARTS = 10
        const val KNOB = 7f
        const val LINE = 5f
        const val HELD = 9f
        const val SWOLLEN = 1.35f
        const val SWELL_MS = 160L
    }
}

internal class V4JumpSign(context: Context, private val theme: ProductTheme, private val ahead: Boolean) : View(context) {
    private val line = ProductGlyphs.paint(theme.label)
    private val figure = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = theme.label
        textAlign = Paint.Align.CENTER
        typeface = ProductType.face(true)
    }
    private var angle = 0f
    private val swing = follow(SWING_MS, PathInterpolator(.3f, .7f, .2f, 1f)) {
        angle = (if (it < PEAK) it / PEAK else (1 - it) / (1 - PEAK)) * if (ahead) SWING else -SWING
        invalidate()
    }

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    fun swing() {
        swing.cancel()
        swing.start()
    }

    override fun onDraw(canvas: Canvas) {
        val middle = height * CENTER
        canvas.save()
        canvas.rotate(angle, width / 2f, middle)
        ProductGlyphs.draw(canvas, if (ahead) "ahead" else "behind", line, width.toFloat(), height.toFloat())
        canvas.restore()
        figure.textSize = height * FIGURE
        canvas.drawText(V4Jump.STEP.toString(), width / 2f, middle - (figure.ascent() + figure.descent()) / 2 - height * LEAN, figure)
    }

    private companion object {
        const val SWING_MS = 360L
        const val PEAK = .35f
        const val SWING = 38f
        const val CENTER = 13.39f / 24
        const val FIGURE = .33f
        const val LEAN = .01f
    }
}

internal class V4PlayerKeys(context: Context, private val theme: ProductTheme) : ProductEqualRow(context, 0, 0, grid = true) {
    val rowWidth get() = seen() * theme.dp(ProductTheme.MIN_TARGET_DP)

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        if (width < rowWidth) return super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        val shown = seen()
        val play = theme.dp(PLAY)
        val key = if (shown < 2) 0 else min(theme.dp(KEY), (width - play) / (shown - 1)).coerceAtLeast(theme.dp(ProductTheme.MIN_TARGET_DP))
        for (index in 0 until childCount) {
            val child = getChildAt(index)
            if (child.visibility == GONE) continue
            val size = MeasureSpec.makeMeasureSpec(if (child.tag == V4PlayerKey.PLAY) min(play, max(key, width - key * (shown - 1))) else key, MeasureSpec.EXACTLY)
            child.measure(size, size)
        }
        setMeasuredDimension(width, theme.dp(TALL))
    }

    private fun seen(): Int {
        var count = 0
        for (index in 0 until childCount) if (getChildAt(index).visibility != GONE) count++
        return count
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        if (width < rowWidth) return super.onLayout(changed, l, t, r, b)
        var used = 0
        for (index in 0 until childCount) if (getChildAt(index).visibility != GONE) used += getChildAt(index).measuredWidth
        val shown = seen()
        val free = (width - used).coerceAtLeast(0)
        val gap = if (shown < 2) 0 else min(free / (shown - 1), if (shown == V4PlayerKey.entries.size) free else theme.dp(APART))
        var x = (width - used - gap * (shown - 1).coerceAtLeast(0)) / 2
        for (index in 0 until childCount) {
            val child = getChildAt(index)
            if (child.visibility == GONE) continue
            val y = (height - child.measuredHeight) / 2
            child.layout(x, y, x + child.measuredWidth, y + child.measuredHeight)
            x += child.measuredWidth + gap
        }
    }

    companion object {
        const val PLAY = 72
        const val KEY = 56
        const val TALL = 76
        private const val APART = 36

        fun sink(view: View) {
            view.stateListAnimator = StateListAnimator().apply {
                addState(intArrayOf(android.R.attr.state_pressed), shrink(view, PRESSED))
                addState(intArrayOf(), shrink(view, 1f))
            }
        }

        private fun shrink(view: View, to: Float) = android.animation.AnimatorSet().apply {
            playTogether(ObjectAnimator.ofFloat(view, View.SCALE_X, to), ObjectAnimator.ofFloat(view, View.SCALE_Y, to))
            duration = SINK_MS
        }

        private const val PRESSED = .88f
        private const val SINK_MS = 140L
    }
}
