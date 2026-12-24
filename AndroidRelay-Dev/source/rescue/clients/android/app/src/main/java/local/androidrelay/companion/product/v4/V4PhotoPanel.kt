package local.androidrelay.companion.product.v4

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewGroup.MarginLayoutParams
import local.androidrelay.companion.product.ProductMotion
import local.androidrelay.companion.product.ProductSendHead
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.finish
import kotlin.math.abs
import kotlin.math.exp

internal object V4Unfold {
    const val FAST = 350f
    private const val PULLED = .3f
    private const val AWAY = .4f
    private const val BACK = .18f

    fun next(open: Float, was: Float, speed: Float): Int = when {
        speed < -FAST -> if ((was < 0f || open < 0f) && open < PULLED) 0 else 1
        speed > FAST -> if (was > .5f || open > 0f) 0 else -1
        open > (if (was > .5f) 1f - PULLED else PULLED) -> 1
        open < (if (was < -.5f) BACK - 1f else -AWAY) -> -1
        else -> 0
    }
}

@SuppressLint("ViewConstructor")
internal class V4PhotoPanel(
    context: Context,
    private val theme: ProductTheme,
    private val head: ProductSendHead,
    private val middle: View,
    private val strip: V4PhotoField,
    private val keys: View,
) : ViewGroup(context) {
    var above = 0
    var room = 0
        set(value) { if (field != value) { field = value; requestLayout() } }
    var usable = false
        set(value) { if (field != value) { field = value; fold(); requestLayout() } }
    var pinned = true
    var hidden = false
    var moved: (Float) -> Unit = {}
    var asked: () -> Unit = {}
    var kept: (Boolean) -> Unit = {}
    var woke: () -> Unit = {}
    var open = 0f
        private set
    var stowed = false
        private set
    val unfolded: Boolean get() = open > 0f
    val still: Boolean get() = run == null && pulled == null && (open == -1f || open == 0f || open == 1f)
    val top: Float get() = if (open >= 0f) extra * (1f - open) else extra + if (pinned && !stowed) -open * row else 0f
    val spared: Int get() = if (stowed) row else 0
    private val risen: Float get() = if (open < 0f && !pinned && !stowed) -open * row else 0f
    private var row = 0
    private var extra = 0
    private var wide = 0
    private var low = 0
    private var run: ValueAnimator? = null
    private var pulled: Float? = null
    private var from = 0f
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = theme.surface }
    private val window = Rect()

    init {
        setWillNotDraw(false)
        listOf(middle, keys, head).forEach(::addView)
        head.toggled = { settle(if (abs(open) > .5f) 0 else 1) }
        head.stowing = { settle(-1) }
        head.grabbed = ::grab
        head.pulled = ::pull
        head.let = ::let
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        wide = minOf(width, theme.dp(ProductTheme.PAGE_WIDTH)) - 2 * theme.dp(SIDE)
        val across = MeasureSpec.makeMeasureSpec(wide, MeasureSpec.EXACTLY)
        val any = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        keys.measure(MeasureSpec.makeMeasureSpec(wide - 2 * theme.dp(SIDE), MeasureSpec.EXACTLY), any)
        middle.measure(across, any)
        row = if (middle.visibility == GONE) 0 else middle.measuredHeight
        low = theme.dp(ProductSendHead.HEIGHT) + row + (if (row > 0) theme.dp(UNDER) else 0) + keys.measuredHeight + theme.dp(SIDE)
        extra = if (usable) (room - low).takeIf { it >= theme.dp(WORTH) } ?: 0 else 0
        low -= spared
        head.able(usable, extra > 0)
        head.measure(across, any)
        if (extra > 0) middle.measure(across, MeasureSpec.makeMeasureSpec(row + extra, MeasureSpec.EXACTLY))
        (layoutParams as? MarginLayoutParams)?.topMargin = above - extra
        setMeasuredDimension(width, low + extra + theme.dp(BELOW))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val x = (width - wide) / 2
        head.layout(x, 0, x + wide, head.measuredHeight)
        middle.layout(x, head.measuredHeight, x + wide, head.measuredHeight + middle.measuredHeight)
        val floor = low + extra - theme.dp(SIDE)
        keys.layout(x + theme.dp(SIDE), floor - keys.measuredHeight, x + theme.dp(SIDE) + keys.measuredWidth, floor)
        if (extra == 0 && unfolded) fold() else lay()
    }

    private fun lay() {
        val low = minOf(0f, open)
        head.translationY = top
        middle.translationY = top
        keys.translationY = -risen
        middle.alpha = (1f + low * FADES).coerceIn(0f, 1f)
        if (open == -1f) middle.visibility = INVISIBLE else if (middle.visibility == INVISIBLE) middle.visibility = VISIBLE
        if (extra > 0 || open < 0f) {
            window.set(0, 0, middle.width, if (open < 0f) (row * (1f + open)).toInt() else middle.height - top.toInt())
            middle.clipBounds = window
        } else middle.clipBounds = null
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val x = (width - wide) / 2f
        canvas.drawRoundRect(x, top, x + wide, low + extra - risen, theme.px(ROUND), theme.px(ROUND), paint)
    }

    private fun outside(event: MotionEvent) = event.y < top || event.x < (width - wide) / 2 || event.x > (width + wide) / 2

    override fun dispatchTouchEvent(event: MotionEvent): Boolean =
        if (event.actionMasked == MotionEvent.ACTION_DOWN && outside(event)) false else super.dispatchTouchEvent(event)

    override fun dispatchHoverEvent(event: MotionEvent): Boolean = if (outside(event)) false else super.dispatchHoverEvent(event)

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean = unfolded

    fun grab(y: Float) {
        halt()
        prepare()
        pulled = y
        from = open
    }

    fun pull(y: Float) {
        val start = pulled ?: return
        val high = from * (if (from > 0f) extra else row) - (y - start)
        val next = high / (if (high > 0f) extra else row).coerceAtLeast(1)
        show(next.coerceIn(if (from > .5f) 0f else -1f, if (extra > 0) 1f else 0f))
    }

    fun let(speed: Float) {
        if (pulled == null) return
        pulled = null
        settle(V4Unfold.next(open, from, speed / theme.px(1f)), speed)
    }

    fun settle(to: Int, speed: Float = 0f) {
        halt()
        if (!usable) return fold()
        prepare()
        val goal = to.coerceIn(-1, if (extra > 0) 1 else 0).toFloat()
        val start = open - goal
        val least = minOf(open, goal)
        val most = maxOf(open, goal)
        head.place(goal.toInt())
        if (hidden != (goal < 0f)) {
            hidden = goal < 0f
            kept(hidden)
        }
        if (!ProductMotion.on || start == 0f) return rest(goal)
        val pull = -speed / (if (least < 0f) row else extra).coerceAtLeast(1) + PULL * start
        run = ValueAnimator.ofFloat(0f, LAST).apply {
            duration = (LAST * 1_000).toLong()
            interpolator = null
            addUpdateListener {
                val time = it.animatedValue as Float
                val left = (start + pull * time) * exp(-PULL * time)
                if (abs(left) < THERE && time > .1f) it.finish() else show((goal + left).coerceIn(least, most))
            }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) { if (run === animation) { run = null; rest(goal) } }
            })
            start()
        }
    }

    fun fold() {
        halt()
        pulled = null
        val goal = if (usable && hidden) -1f else 0f
        if (open == goal) return
        prepare()
        head.place(goal.toInt())
        rest(goal)
    }

    private fun prepare() {
        if (open == 1f) strip.prepare()
        stow(false)
    }

    private fun rest(goal: Float) {
        show(goal)
        stow(goal == -1f)
    }

    private fun stow(on: Boolean) {
        if (stowed == on) return
        stowed = on
        requestLayout()
        lay()
        if (!on) woke()
    }

    private fun halt() {
        val old = run
        run = null
        old?.cancel()
    }

    private fun show(next: Float) {
        if (open <= 0f && next > 0f) {
            asked()
            strip.prepare()
        }
        if (open > 0f || next > 0f) strip.unfold(next.coerceAtLeast(0f))
        open = next
        head.turn(next)
        lay()
        moved(next)
    }

    private companion object {
        const val SIDE = 12
        const val UNDER = 8
        const val BELOW = 6
        const val WORTH = 84
        const val ROUND = 18f
        const val PULL = 15f
        const val FADES = 1.25f
        const val LAST = 1.2f
        const val THERE = .002f
    }
}
