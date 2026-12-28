package local.androidrelay.companion.product.v4

import android.content.Context
import android.graphics.Outline
import android.graphics.RectF
import android.view.Choreographer
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.WindowInsets
import android.widget.ScrollView
import android.widget.SeekBar
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductMotion
import local.androidrelay.companion.product.ProductTheme
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal object V4PlayerLayout {
    fun lane(landscape: Boolean, free: Int, inset: Int, keys: Int) =
        if (landscape && free / 2 - 2 * inset >= keys) free / 2 else free
}

internal class V4PlayerScroll(context: Context) : ScrollView(context) {
    init {
        isVerticalScrollBarEnabled = false
        overScrollMode = OVER_SCROLL_NEVER
        isFillViewport = false
    }

    override fun shouldDelayChildPressedState() = canScrollVertically(1) || canScrollVertically(-1)
}

internal class V4PlayerPane(
    context: Context,
    private val theme: ProductTheme,
    private val ground: View,
    private val rail: V4CoverRail,
    private val top: View,
    private val body: ScrollView,
    private val keys: V4PlayerKeys,
    private val hint: View,
    private val stage: Stage,
) : ViewGroup(context), Choreographer.FrameCallback {
    interface Stage {
        fun spot(row: RectF, cover: RectF): Boolean
        fun shown(share: Float)
        fun closed()
        fun allows(way: Int): Boolean
        fun turn(way: Int)
        fun sized(side: Float)
    }

    private val calm = ProductMotion.on
    private val spring = V4PlayerSpring()
    private val row = RectF()
    private val mini = RectF()
    private val place = IntArray(2)
    private var edges = ProductInsets.Edges(0, 0, 0, 0)
    private var running = false
    private var lastFrame = 0L
    private var ready = false
    private var gone = false
    private var middleX = 0f
    private var middleY = 0f
    private var clipLeft = 0f
    private var clipTop = 0f
    private var clipRight = 0f
    private var clipBottom = 0f
    private var clipRound = 0f
    private var speed: VelocityTracker? = null
    private var finger = NONE
    private var axis = Axis.NONE
    private var able = false
    private var fromX = 0f
    private var fromY = 0f
    private var fromOpen = 0f
    private var fromShift = 0f
    var side = 0f
        private set

    private enum class Axis { NONE, ACROSS, DOWN }

    init {
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) =
                outline.setRoundRect(clipLeft.roundToInt(), clipTop.roundToInt(), clipRight.roundToInt(), clipBottom.roundToInt(), clipRound)
        }
        listOf(ground, rail, top, body, hint).forEach(::addView)
        listOf(ground, top, body).forEach { it.forceHasOverlappingRendering(false) }
    }

    fun open(at: Float) {
        spring.rest(at)
        spring.aim(1f)
    }

    fun close(push: Float = 0f) {
        if (gone || spring.goal == 0f) return
        look()
        spring.aim(0f, push)
        go()
    }

    val closing get() = spring.goal == 0f

    override fun onApplyWindowInsets(insets: WindowInsets): WindowInsets {
        val next = ProductInsets.edges(insets)
        if (next != edges) {
            edges = next
            requestLayout()
        }
        return insets
    }

    override fun shouldDelayChildPressedState() = false

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val height = MeasureSpec.getSize(heightMeasureSpec)
        setMeasuredDimension(width, height)
        val free = width - edges.left - edges.right
        val tall = height - edges.top - edges.bottom
        val inset = theme.dp(MARGIN - LAP)
        val lane = V4PlayerLayout.lane(width > height, free, inset, keys.rowWidth)
        val beside = lane < free
        top.measure(exactly(lane), MeasureSpec.UNSPECIFIED)
        val words = min(lane - 2 * inset, theme.dp(WORDS))
        body.measure(exactly(words), MeasureSpec.UNSPECIFIED)
        val below = tall - top.measuredHeight - theme.dp(TIGHT)
        val room = if (beside) min(lane - 2 * theme.dp(MARGIN), tall - top.measuredHeight - theme.dp(MARGIN))
            else min(lane - 2 * theme.dp(BESIDE_COVER), below - body.measuredHeight)
        val least = if (beside) theme.dp(LEAST) else min(theme.dp(LEAST), below - theme.dp(V4PlayerKeys.TALL))
        val next = room.coerceIn(max(1, min(least, lane - 2 * theme.dp(MARGIN))), theme.dp(MOST)).toFloat()
        val left = if (beside) tall - theme.dp(TIGHT) / 2 else below - next.roundToInt()
        if (body.measuredHeight > left) body.measure(exactly(words), exactly(max(left, 0)))
        ground.measure(exactly(width), exactly(height))
        rail.measure(exactly(lane), exactly(next.roundToInt() + 2 * theme.dp(SHADE)))
        hint.measure(MeasureSpec.makeMeasureSpec(lane, MeasureSpec.AT_MOST), MeasureSpec.UNSPECIFIED)
        if (next != side) {
            side = next
            rail.room(next)
            stage.sized(next)
        }
    }

    private fun exactly(size: Int) = MeasureSpec.makeMeasureSpec(size, MeasureSpec.EXACTLY)

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val lane = this.top.measuredWidth
        val beside = lane < width - edges.left - edges.right
        ground.layout(0, 0, width, height)
        this.top.layout(edges.left, edges.top, edges.left + lane, edges.top + this.top.measuredHeight)
        val from = this.top.bottom
        val size = side.roundToInt()
        val x = edges.left + lane / 2
        val y: Int
        if (beside) {
            y = from + (height - edges.bottom - from - size) / 2 + size / 2
            val start = edges.left + lane + (lane - body.measuredWidth) / 2
            val high = edges.top + (height - edges.top - edges.bottom - body.measuredHeight) / 2
            body.layout(start, high, start + body.measuredWidth, high + body.measuredHeight)
        } else {
            val spare = (height - edges.bottom - from - size - body.measuredHeight).coerceAtLeast(0)
            y = from + spare * ABOVE / ALL + size / 2
            val high = y + size / 2 + spare * MIDDLE / ALL
            val start = edges.left + (lane - body.measuredWidth) / 2
            body.layout(start, high, start + body.measuredWidth, high + body.measuredHeight)
        }
        rail.layout(x - rail.measuredWidth / 2, y - rail.measuredHeight / 2, x - rail.measuredWidth / 2 + rail.measuredWidth, y - rail.measuredHeight / 2 + rail.measuredHeight)
        rail.pivotX = rail.width / 2f
        rail.pivotY = rail.height / 2f
        hint.layout(x - hint.measuredWidth / 2, y - hint.measuredHeight / 2, x - hint.measuredWidth / 2 + hint.measuredWidth, y - hint.measuredHeight / 2 + hint.measuredHeight)
        middleX = x.toFloat()
        middleY = y.toFloat()
        if (!ready) {
            ready = true
            look()
            if (!spring.still) go()
        }
        settle()
    }

    private fun look() {
        if (!stage.spot(row, mini) || row.isEmpty) {
            row.set(0f, height.toFloat(), width.toFloat(), height + 1f)
            mini.set(width / 2f, height.toFloat(), width / 2f + 1, height + 1f)
            return
        }
        getLocationOnScreen(place)
        row.offset(-place[0].toFloat(), -place[1].toFloat())
        mini.offset(-place[0].toFloat(), -place[1].toFloat())
    }

    private fun settle() {
        val open = if (calm) spring.at else 1f
        alpha = if (calm) 1f else spring.at
        clipLeft = between(row.left, 0f, open)
        clipTop = between(row.top, 0f, open)
        clipRight = between(row.right, width.toFloat(), open)
        clipBottom = between(row.bottom, height.toFloat(), open)
        clipRound = between(theme.px(ROW_ROUND), if (open > FLAT) 0f else theme.px(SCREEN_ROUND), min(1f, open * 3))
        invalidateOutline()
        ground.alpha = (open * 7).coerceIn(0f, 1f)
        val words = ((open - WORDS_FROM) / WORDS_FOR).coerceIn(0f, 1f)
        top.alpha = words
        body.alpha = words
        body.translationY = (1 - open) * theme.px(BODY_RISE)
        top.translationY = (open - 1) * theme.px(TOP_DROP)
        val cover = rail.showing
        val small = min(cover.wide, cover.tall).coerceAtLeast(1f)
        val size = between(mini.width() / small, 1f, open)
        rail.scaleX = size
        rail.scaleY = size
        rail.translationX = (mini.centerX() - middleX) * (1 - open)
        rail.translationY = (mini.centerY() - middleY) * (1 - open)
        rail.open(open, theme.px(between(MINI_ROUND, V4CoverRail.ROUND, open)) / size)
        stage.shown(spring.at)
    }

    fun refit() { if (ready) settle() }

    private fun go() {
        if (running || gone || !ready) return
        running = true
        lastFrame = System.nanoTime()
        Choreographer.getInstance().postFrameCallback(this)
    }

    private fun halt() {
        running = false
        Choreographer.getInstance().removeFrameCallback(this)
    }

    override fun doFrame(now: Long) {
        if (!running) return
        val seconds = ((now - lastFrame) / 1e9f).coerceIn(0f, LONGEST)
        lastFrame = max(now, lastFrame)
        spring.step(seconds)
        if (spring.goal == 0f && spring.at < NEAR) spring.rest(0f)
        settle()
        if (!spring.still) Choreographer.getInstance().postFrameCallback(this)
        else {
            running = false
            if (spring.goal == 0f) leave()
        }
    }

    private fun leave() {
        if (gone) return
        gone = true
        stage.closed()
    }

    fun drop() {
        gone = true
        halt()
        speed?.recycle()
        speed = null
    }

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            begin(event)
            return spring.at < SETTLED
        }
        speed?.addMovement(event)
        if (axis == Axis.NONE && !decide(event)) return false
        follow(event)
        return true
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) return true
        if (finger == NONE) return true
        speed?.addMovement(event)
        if (axis != Axis.NONE || decide(event)) follow(event)
        val over = event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL ||
            event.actionMasked == MotionEvent.ACTION_POINTER_UP && event.getPointerId(event.actionIndex) == finger
        if (over) release(event.actionMasked == MotionEvent.ACTION_CANCEL)
        return true
    }

    private fun begin(event: MotionEvent) {
        speed?.recycle()
        speed = VelocityTracker.obtain().also { it.addMovement(event) }
        finger = event.getPointerId(0)
        axis = Axis.NONE
        fromX = event.x
        fromY = event.y
        able = spring.at < SETTLED || !on(this, event.x, event.y)
        if (spring.at < SETTLED) halt()
    }

    private fun on(view: View, x: Float, y: Float): Boolean {
        if (view is SeekBar) return true
        if (view !is ViewGroup) return false
        for (index in 0 until view.childCount) {
            val child = view.getChildAt(index)
            val inX = x + view.scrollX - child.left - child.translationX
            val inY = y + view.scrollY - child.top - child.translationY
            if (child.visibility == VISIBLE && inX >= 0 && inY >= 0 && inX < child.width && inY < child.height && on(child, inX, inY)) return true
        }
        return false
    }

    private fun decide(event: MotionEvent): Boolean {
        if (!able || event.actionMasked != MotionEvent.ACTION_MOVE) return false
        val index = event.findPointerIndex(finger)
        if (index < 0) return false
        val across = event.getX(index) - fromX
        val down = event.getY(index) - fromY
        if (hypot(across, down) < theme.px(V4PlayerPull.TOUCHED)) return false
        val open = spring.at >= SETTLED
        if (abs(across) > abs(down) && open) {
            axis = Axis.ACROSS
            fromShift = rail.grab()
        } else {
            if (open && inside(body, fromX, fromY) && body.canScrollVertically(if (down > 0) -1 else 1)) {
                able = false
                return false
            }
            axis = Axis.DOWN
            halt()
            look()
            fromOpen = spring.at
        }
        val slack = theme.px(V4PlayerPull.TOUCHED)
        fromX += across.coerceIn(-slack, slack)
        fromY += down.coerceIn(-slack, slack)
        return true
    }

    private fun inside(view: View, x: Float, y: Float) = x >= view.left && x < view.right && y >= view.top && y < view.bottom

    private val room get() = max(row.top, theme.px(SHORTEST))

    private fun follow(event: MotionEvent) {
        val index = event.findPointerIndex(finger)
        if (index < 0 || event.actionMasked == MotionEvent.ACTION_CANCEL) return
        if (axis == Axis.ACROSS) {
            val by = event.getX(index) - fromX
            rail.drag(fromShift + if (stage.allows(if (by < 0) 1 else -1)) by else by * STIFF)
        } else {
            spring.hold(V4PlayerPull.follow(fromOpen, event.getY(index) - fromY, room))
            settle()
        }
    }

    private fun release(cut: Boolean) {
        val meter = speed ?: return
        meter.computeCurrentVelocity(1)
        val across = meter.getXVelocity(finger) / theme.px(1f)
        val down = meter.getYVelocity(finger) / theme.px(1f)
        meter.recycle()
        speed = null
        finger = NONE
        val was = axis
        axis = Axis.NONE
        when (was) {
            Axis.ACROSS -> {
                val way = if (cut) 0 else V4PlayerPull.turns(rail.grab() / theme.px(1f), across)
                if (way != 0 && stage.allows(way)) stage.turn(way) else rail.home()
            }
            Axis.DOWN -> {
                val push = -down * theme.px(1f) * 1_000 / room
                spring.aim(if (!cut && V4PlayerPull.closes(spring.at, down)) 0f else 1f, push)
            }
            Axis.NONE -> spring.aim(spring.goal, 0f)
        }
        if (spring.still && spring.goal == 0f) leave() else go()
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        halt()
    }

    private companion object {
        const val NONE = -1
        const val MARGIN = 28
        const val LAP = 8
        const val WORDS = 436
        const val BESIDE_COVER = 36
        const val TIGHT = 40
        const val LEAST = 144
        const val MOST = 360
        const val SHADE = 36
        const val ABOVE = 22
        const val MIDDLE = 28
        const val ALL = 86
        const val ROW_ROUND = 14f
        const val SCREEN_ROUND = 34f
        const val MINI_ROUND = 9f
        const val FLAT = .995f
        const val WORDS_FROM = .66f
        const val WORDS_FOR = .3f
        const val BODY_RISE = 90f
        const val TOP_DROP = 14f
        const val LONGEST = .032f
        const val NEAR = .004f
        const val SETTLED = .9f
        const val STIFF = .18f
        const val SHORTEST = 160f
    }
}
