package local.androidrelay.companion.product

import android.view.MotionEvent
import android.view.View
import local.androidrelay.companion.relay.ReverseScreenInputPort

internal enum class ReverseScreenPointerMode { DIRECT, TRACKPAD }

internal interface ReverseScreenPointerSink {
    val ready: Boolean
    fun pointer(action: String, x: Long, y: Long, button: Int? = null)
    fun scroll(x: Long, y: Long, dx: Int, dy: Int)
    fun finish()
    fun cancel()
}

internal enum class ReverseScreenTouchKind { DOWN, POINTER_DOWN, MOVE, POINTER_UP, UP, CANCEL }
internal class ReverseScreenTouchPoint(val id: Int, val x: Float, val y: Float)
internal class ReverseScreenTouchFrame(val kind: ReverseScreenTouchKind, val time: Long, val points: List<ReverseScreenTouchPoint>,
    val changed: Int = -1, val secondary: Boolean = false)
internal class ReverseScreenTouchArea(val contentLeft: Float, val contentTop: Float, val contentWidth: Int, val contentHeight: Int,
    val width: Int, val height: Int)

internal class ReverseScreenPointerEngine(private val sink: ReverseScreenPointerSink, private val gesture: ReverseScreenGestureState,
    private val slop: Float, private val cursorMoved: (Long, Long) -> Unit = { _, _ -> }) {
    var mode = ReverseScreenPointerMode.DIRECT
        set(value) { if (field != value) { cancel(); field = value } }
    var naturalScroll = true
    var rightArmed = false
        private set
    var cursorX = CENTER
        private set
    var cursorY = CENTER
        private set
    private val held = sortedSetOf<Int>()
    private var touchButton = -1
    private var ignored = false
    private var twoFinger = false
    private var moved = false
    private var scrolled = false
    private var downAt = -1L
    private var startX = 0f; private var startY = 0f
    private var lastX = 0f; private var lastY = 0f
    private var scrollX = 0f; private var scrollY = 0f
    private var remainderX = 0f; private var remainderY = 0f

    val idle get() = gesture.empty && held.isEmpty()
    val heldButtons: Set<Int> get() = held

    fun handle(frame: ReverseScreenTouchFrame, area: ReverseScreenTouchArea): Boolean {
        if (frame.kind == ReverseScreenTouchKind.CANCEL) { cancel(); return true }
        if (!sink.ready) { if (frame.kind == ReverseScreenTouchKind.DOWN) return false; return true }
        if (frame.kind != ReverseScreenTouchKind.DOWN && ignored) { if (frame.kind == ReverseScreenTouchKind.UP) ignored = false; return true }
        if (mode == ReverseScreenPointerMode.DIRECT) direct(frame, area) else trackpad(frame, area)
        return true
    }

    private fun direct(frame: ReverseScreenTouchFrame, area: ReverseScreenTouchArea) {
        when (frame.kind) {
            ReverseScreenTouchKind.DOWN -> {
                val p = frame.points.firstOrNull() ?: return
                val point = ReverseScreenTouchGeometry.normalized(p.x - area.contentLeft, p.y - area.contentTop, area.contentWidth, area.contentHeight)
                if (point == null) { ignored = true; return }
                ignored = false
                val button = if (rightArmed || frame.secondary) 1 else 0
                rightArmed = false
                gesture.touchDown(p.id, button); touchButton = button
                setCursor(point.first, point.second)
                sink.pointer("down", cursorX, cursorY, button)
            }
            ReverseScreenTouchKind.POINTER_DOWN -> {
                if (touchButton >= 0) { sink.pointer("up", cursorX, cursorY, touchButton); touchButton = -1 }
                gesture.pointerID = -1; gesture.scrolling = true
                centroid(frame.points).let { scrollX = it.first; scrollY = it.second }
            }
            ReverseScreenTouchKind.MOVE -> {
                if (gesture.scrolling) { if (frame.points.size >= 2) scrollBy(frame.points) }
                else if (touchButton >= 0) {
                    val p = frame.points.firstOrNull { it.id == gesture.pointerID } ?: return
                    val point = ReverseScreenTouchGeometry.clamped(p.x - area.contentLeft, p.y - area.contentTop, area.contentWidth, area.contentHeight) ?: return
                    setCursor(point.first, point.second)
                    sink.pointer("move", cursorX, cursorY)
                }
            }
            ReverseScreenTouchKind.POINTER_UP -> if (gesture.scrolling) {
                if (frame.points.size >= 2) scrollBy(frame.points)
                endTouch(); ignored = true
            }
            ReverseScreenTouchKind.UP -> {
                if (touchButton >= 0) sink.pointer("up", cursorX, cursorY, touchButton)
                endTouch()
            }
            ReverseScreenTouchKind.CANCEL -> Unit
        }
    }

    private fun trackpad(frame: ReverseScreenTouchFrame, area: ReverseScreenTouchArea) {
        when (frame.kind) {
            ReverseScreenTouchKind.DOWN -> {
                val p = frame.points.firstOrNull() ?: return
                ignored = false; twoFinger = false; moved = false; scrolled = false; downAt = frame.time
                startX = p.x; startY = p.y; lastX = p.x; lastY = p.y
                gesture.touchDown(p.id, 0)
            }
            ReverseScreenTouchKind.POINTER_DOWN -> {
                twoFinger = true
                centroid(frame.points).let { scrollX = it.first; scrollY = it.second; startX = it.first; startY = it.second }
            }
            ReverseScreenTouchKind.MOVE, ReverseScreenTouchKind.POINTER_UP -> moveTrackpad(frame, area)
            ReverseScreenTouchKind.UP -> {
                if (!twoFinger) moveTrackpad(frame, area)
                val quick = downAt >= 0 && frame.time - downAt <= TAP_MILLIS
                if (quick && !twoFinger && !moved) click(0)
                else if (quick && twoFinger && !scrolled) click(1)
                endTouch()
            }
            ReverseScreenTouchKind.CANCEL -> Unit
        }
    }

    private fun moveTrackpad(frame: ReverseScreenTouchFrame, area: ReverseScreenTouchArea) {
        if (twoFinger) {
            if (frame.points.size < 2) return
            val c = centroid(frame.points)
            if (!scrolled && hypot(c.first - startX, c.second - startY) <= slop) return
            scrolled = true; scrollBy(frame.points)
        } else {
            val p = frame.points.firstOrNull { it.id == gesture.pointerID } ?: return
            if (!moved && hypot(p.x - startX, p.y - startY) <= slop) return
            if (p.x == lastX && p.y == lastY) return
            moved = true
            val unit = TRACKPAD_GAIN * 1_000_000.0 / maxOf(area.width, area.height, 1)
            setCursor(cursorX + ((p.x - lastX) * unit).toLong(), cursorY + ((p.y - lastY) * unit).toLong())
            lastX = p.x; lastY = p.y
            sink.pointer("move", cursorX, cursorY)
        }
    }

    fun buttonDown(button: Int): Boolean {
        if (!sink.ready || button !in 0..1 || !held.add(button)) return false
        sink.pointer("down", cursorX, cursorY, button); return true
    }
    fun buttonUp(button: Int) {
        if (!held.remove(button)) return
        sink.pointer("up", cursorX, cursorY, button)
        if (idle) sink.finish()
    }
    fun click(button: Int) {
        if (!sink.ready || button !in 0..1 || button in held) return
        sink.pointer("down", cursorX, cursorY, button); sink.pointer("up", cursorX, cursorY, button)
        if (idle) sink.finish()
    }
    fun armRight() { rightArmed = !rightArmed }

    fun forget() {
        held.clear(); rightArmed = false; touchButton = -1; twoFinger = false; moved = false; scrolled = false
        ignored = ignored || gesture.pointerID >= 0 || gesture.scrolling
        downAt = -1L
        remainderX = 0f; remainderY = 0f
        gesture.clear()
    }
    fun cancel() { forget(); sink.cancel() }

    private fun endTouch() {
        touchButton = -1; twoFinger = false; moved = false; scrolled = false
        remainderX = 0f; remainderY = 0f
        gesture.touchReset()
        if (idle) sink.finish()
    }
    private fun scrollBy(points: List<ReverseScreenTouchPoint>) {
        val c = centroid(points)
        val sign = if (naturalScroll) 1 else -1
        val x = (c.first - scrollX) * sign + remainderX
        val y = (c.second - scrollY) * sign + remainderY
        val dx = x.toInt(); val dy = y.toInt()
        remainderX = x - dx; remainderY = y - dy
        if (dx != 0 || dy != 0) sink.scroll(cursorX, cursorY, dx, dy)
        scrollX = c.first; scrollY = c.second
    }
    private fun setCursor(x: Long, y: Long) {
        cursorX = x.coerceIn(0, 1_000_000); cursorY = y.coerceIn(0, 1_000_000)
        cursorMoved(cursorX, cursorY)
    }
    private fun centroid(points: List<ReverseScreenTouchPoint>): Pair<Float, Float> =
        if (points.isEmpty()) 0f to 0f else points.map { it.x }.average().toFloat() to points.map { it.y }.average().toFloat()
    private fun hypot(x: Float, y: Float) = kotlin.math.hypot(x.toDouble(), y.toDouble())

    companion object {
        const val CENTER = 500_000L
        const val TRACKPAD_GAIN = 1.5
        const val TAP_MILLIS = 250L
    }
}

internal class ReverseScreenTouchController(private val engine: ReverseScreenPointerEngine, private val content: View) : View.OnTouchListener {
    override fun onTouch(view: View, event: MotionEvent): Boolean {
        val kind = when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> ReverseScreenTouchKind.DOWN
            MotionEvent.ACTION_POINTER_DOWN -> ReverseScreenTouchKind.POINTER_DOWN
            MotionEvent.ACTION_MOVE -> ReverseScreenTouchKind.MOVE
            MotionEvent.ACTION_POINTER_UP -> ReverseScreenTouchKind.POINTER_UP
            MotionEvent.ACTION_UP -> ReverseScreenTouchKind.UP
            MotionEvent.ACTION_CANCEL -> ReverseScreenTouchKind.CANCEL
            else -> return true
        }
        val points = (0 until event.pointerCount).map { ReverseScreenTouchPoint(event.getPointerId(it), event.getX(it), event.getY(it)) }
        val changed = when (kind) {
            ReverseScreenTouchKind.POINTER_DOWN, ReverseScreenTouchKind.POINTER_UP -> event.getPointerId(event.actionIndex)
            ReverseScreenTouchKind.DOWN, ReverseScreenTouchKind.UP -> event.getPointerId(0)
            else -> -1
        }
        val frame = ReverseScreenTouchFrame(kind, event.eventTime, points, changed, event.buttonState and MotionEvent.BUTTON_SECONDARY != 0)
        return engine.handle(frame, ReverseScreenTouchArea(content.left.toFloat(), content.top.toFloat(), content.width, content.height, view.width, view.height))
    }
}

internal class ReverseScreenPortPointerSink(private val port: ReverseScreenInputPort) : ReverseScreenPointerSink {
    override val ready get() = port.ready
    override fun pointer(action: String, x: Long, y: Long, button: Int?) = port.pointer(action, x, y, button)
    override fun scroll(x: Long, y: Long, dx: Int, dy: Int) = port.scroll(x, y, dx, dy)
    override fun finish() = port.finish()
    override fun cancel() = port.cancel()
}

internal object ReverseScreenTouchGeometry {
    fun normalized(x: Float, y: Float, width: Int, height: Int): Pair<Long, Long>? {
        if (!x.isFinite() || !y.isFinite() || width < 2 || height < 2 || x < 0 || y < 0 || x > width - 1 || y > height - 1) return null
        return Pair((x.toDouble() / (width - 1) * 1_000_000).toLong(), (y.toDouble() / (height - 1) * 1_000_000).toLong())
    }
    fun clamped(x: Float, y: Float, width: Int, height: Int): Pair<Long, Long>? {
        if (!x.isFinite() || !y.isFinite() || width < 2 || height < 2) return null
        return normalized(x.coerceIn(0f, (width - 1).toFloat()), y.coerceIn(0f, (height - 1).toFloat()), width, height)
    }
}
