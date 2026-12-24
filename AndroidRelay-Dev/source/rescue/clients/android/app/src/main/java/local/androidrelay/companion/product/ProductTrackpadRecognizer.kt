package local.androidrelay.companion.product

import kotlin.math.hypot

internal enum class TrackpadFrameKind { DOWN, POINTER_DOWN, MOVE, POINTER_UP, UP, CANCEL }

internal data class TrackpadPointer(val id: Int, val x: Float, val y: Float)

internal class TrackpadButtons(private val send: (TrackpadButton, Boolean) -> Unit) {
    private val presses = mutableListOf<TrackpadButton>()

    fun held(button: TrackpadButton) = button in presses

    fun set(button: TrackpadButton, down: Boolean) {
        val wasHeld = held(button)
        if (down) presses.add(button) else presses.remove(button)
        if (wasHeld != held(button)) send(button, down)
    }

    fun releaseAll() {
        val held = presses.distinct()
        presses.clear()
        held.forEach { send(it, false) }
    }
}

internal data class TrackpadFrame(
    val timeMillis: Long,
    val kind: TrackpadFrameKind,
    val pointers: List<TrackpadPointer>,
    val changedId: Int = -1,
)

internal interface TrackpadSink {
    fun advance(timeMillis: Long) {}
    fun move(dx: Double, dy: Double)
    fun scroll(dx: Double, dy: Double, phase: TrackpadScrollPhase)
    fun button(button: TrackpadButton, down: Boolean)
    fun click(button: TrackpadButton)
    fun menuRequested() {}
    fun unsupported(fingers: Int) {}
    fun gestureEnded() {}
    fun discardPending() {}
    fun cancelled() {}
}

internal class TrackpadConfig(
    val density: Float,
    val pointerGain: Double = 1.6,
    val scrollGain: Double = 1.0,
    val naturalScroll: Boolean = true,
    val tapSlopDp: Float = 8f,
    val tapTimeoutMillis: Long = 250,
    val dragWindowMillis: Long = 300,
    val topEdgeDp: Float = 24f,
    val menuSwipeDp: Float = 48f,
)

internal class TrackpadRecognizer(private val config: TrackpadConfig, private val sink: TrackpadSink,
    private val held: (TrackpadButton) -> Boolean = { false }) {
    private enum class Mode { IDLE, ONE, POINTER, DRAGGING, TWO, SCROLLING, IGNORE }

    private var mode = Mode.IDLE
    private val slop = config.tapSlopDp * config.density
    private val edge = config.topEdgeDp * config.density
    private val menuSwipe = config.menuSwipeDp * config.density

    private var primary = -1
    private var startX = 0f; private var startY = 0f
    private var lastX = 0f; private var lastY = 0f
    private var downTime = 0L
    private var lastTapTime = Long.MIN_VALUE / 2
    private var lastTapX = 0f; private var lastTapY = 0f
    private var dragArmed = false

    private lateinit var twoA: TrackpadPointer
    private lateinit var twoB: TrackpadPointer
    private var twoStartX = 0f; private var twoStartY = 0f
    private var twoLastX = 0f; private var twoLastY = 0f
    private var twoTime: Long? = null
    private var twoInEdge = false

    fun handle(frame: TrackpadFrame) {
        sink.advance(frame.timeMillis)
        when (frame.kind) {
            TrackpadFrameKind.CANCEL -> reset()
            TrackpadFrameKind.DOWN -> down(frame)
            TrackpadFrameKind.POINTER_DOWN -> pointerDown(frame)
            TrackpadFrameKind.MOVE -> move(frame)
            TrackpadFrameKind.POINTER_UP -> pointerUp(frame)
            TrackpadFrameKind.UP -> up(frame)
        }
    }

    fun reset() {
        sink.discardPending()
        endActive()
        mode = Mode.IDLE
        dragArmed = false
        lastTapTime = Long.MIN_VALUE / 2
        sink.cancelled()
    }

    private fun endActive() {
        if (mode == Mode.DRAGGING) sink.button(TrackpadButton.LEFT, false)
        if (mode == Mode.SCROLLING) sink.scroll(0.0, 0.0, TrackpadScrollPhase.END)
    }

    private fun down(f: TrackpadFrame) {
        if (mode != Mode.IDLE) endActive()
        val p = f.pointers.firstOrNull { it.id == f.changedId } ?: f.pointers.firstOrNull() ?: return
        mode = Mode.ONE
        primary = p.id
        startX = p.x; startY = p.y; lastX = p.x; lastY = p.y
        downTime = f.timeMillis
        dragArmed = f.timeMillis - lastTapTime <= config.dragWindowMillis &&
            hypot(p.x - lastTapX, p.y - lastTapY) <= slop * 6
        lastTapTime = Long.MIN_VALUE / 2
    }

    private fun pointerDown(f: TrackpadFrame) {
        val count = f.pointers.size
        when {
            mode == Mode.IDLE -> mode = Mode.IGNORE
            count >= 3 -> {
                if (mode == Mode.POINTER || mode == Mode.DRAGGING) sink.gestureEnded()
                endActive(); mode = Mode.IGNORE; dragArmed = false; sink.unsupported(count)
            }
            mode == Mode.ONE -> {
                val a = f.pointers.firstOrNull { it.id == primary }
                val b = f.pointers.firstOrNull { it.id == f.changedId }
                if (a == null || b == null) { mode = Mode.IGNORE; return }
                mode = Mode.TWO
                twoA = a; twoB = b
                twoStartX = (a.x + b.x) / 2; twoStartY = (a.y + b.y) / 2
                twoLastX = twoStartX; twoLastY = twoStartY
                twoTime = f.timeMillis
                twoInEdge = startY <= edge && b.y <= edge
                dragArmed = false
            }
            mode == Mode.POINTER || mode == Mode.DRAGGING -> { sink.gestureEnded(); endActive(); mode = Mode.IGNORE }
            else -> Unit
        }
    }

    private fun move(f: TrackpadFrame) {
        when (mode) {
            Mode.ONE -> {
                val p = f.pointers.firstOrNull { it.id == primary } ?: return
                if (hypot(p.x - startX, p.y - startY) > slop) {
                    mode = if (dragArmed && !held(TrackpadButton.LEFT)) { sink.button(TrackpadButton.LEFT, true); Mode.DRAGGING } else Mode.POINTER
                    emitMove(p.x - startX, p.y - startY)
                    lastX = p.x; lastY = p.y
                }
            }
            Mode.POINTER, Mode.DRAGGING -> {
                val p = f.pointers.firstOrNull { it.id == primary } ?: return
                emitMove(p.x - lastX, p.y - lastY)
                lastX = p.x; lastY = p.y
            }
            Mode.TWO -> {
                val a = f.pointers.firstOrNull { it.id == twoA.id } ?: return
                val b = f.pointers.firstOrNull { it.id == twoB.id } ?: return
                val cx = (a.x + b.x) / 2; val cy = (a.y + b.y) / 2
                if (!withinTap(a, b)) twoTime = null
                if (twoInEdge) {
                    if (cy - twoStartY > menuSwipe) { mode = Mode.IGNORE; sink.menuRequested() }
                } else if (hypot(cx - twoStartX, cy - twoStartY) > slop) {
                    mode = Mode.SCROLLING
                    emitScroll(cx - twoStartX, cy - twoStartY, TrackpadScrollPhase.BEGIN)
                    twoLastX = cx; twoLastY = cy
                }
            }
            Mode.SCROLLING -> {
                val a = f.pointers.firstOrNull { it.id == twoA.id } ?: return
                val b = f.pointers.firstOrNull { it.id == twoB.id } ?: return
                val cx = (a.x + b.x) / 2; val cy = (a.y + b.y) / 2
                emitScroll(cx - twoLastX, cy - twoLastY, TrackpadScrollPhase.CHANGE)
                twoLastX = cx; twoLastY = cy
            }
            else -> Unit
        }
    }

    private fun pointerUp(f: TrackpadFrame) {
        when (mode) {
            Mode.TWO -> { twoTap(f); mode = Mode.IGNORE }
            Mode.SCROLLING -> {
                move(f)
                sink.scroll(0.0, 0.0, TrackpadScrollPhase.END)
                mode = Mode.IGNORE
            }
            else -> Unit
        }
    }

    private fun up(f: TrackpadFrame) {
        if (mode == Mode.ONE || mode == Mode.POINTER || mode == Mode.DRAGGING) move(f)
        when (mode) {
            Mode.ONE -> {
                if (f.timeMillis - downTime <= config.tapTimeoutMillis && !held(TrackpadButton.LEFT)) {
                    sink.click(TrackpadButton.LEFT)
                    lastTapTime = f.timeMillis; lastTapX = startX; lastTapY = startY
                }
            }
            Mode.POINTER -> sink.gestureEnded()
            Mode.DRAGGING -> { sink.gestureEnded(); sink.button(TrackpadButton.LEFT, false) }
            Mode.SCROLLING -> sink.scroll(0.0, 0.0, TrackpadScrollPhase.END)
            Mode.TWO -> twoTap(f)
            else -> Unit
        }
        mode = Mode.IDLE
        dragArmed = false
    }

    private fun twoTap(f: TrackpadFrame) {
        val start = twoTime ?: return
        val a = f.pointers.firstOrNull { it.id == twoA.id }
        val b = f.pointers.firstOrNull { it.id == twoB.id }
        if (a != null && b != null && f.timeMillis - start <= config.tapTimeoutMillis && withinTap(a, b) &&
            !held(TrackpadButton.RIGHT)) sink.click(TrackpadButton.RIGHT)
    }

    private fun withinTap(a: TrackpadPointer, b: TrackpadPointer) =
        hypot(a.x - twoA.x, a.y - twoA.y) <= slop && hypot(b.x - twoB.x, b.y - twoB.y) <= slop

    private fun emitMove(dxPx: Float, dyPx: Float) {
        if (dxPx == 0f && dyPx == 0f) return
        val k = config.pointerGain / config.density
        sink.move(dxPx * k, dyPx * k)
    }

    private fun emitScroll(dxPx: Float, dyPx: Float, phase: TrackpadScrollPhase) {
        if (phase == TrackpadScrollPhase.CHANGE && dxPx == 0f && dyPx == 0f) return
        val k = (if (config.naturalScroll) 1.0 else -1.0) * config.scrollGain / config.density
        sink.scroll(dxPx * k, dyPx * k, phase)
    }
}

internal class TrackpadCoalescer(private val out: TrackpadSink, private val minIntervalMillis: Long = 16,
    private val schedule: (Long, () -> Unit) -> (() -> Unit) = ::scheduleTrackpadTask) : TrackpadSink {
    private var moveX = 0.0; private var moveY = 0.0
    private var scrollX = 0.0; private var scrollY = 0.0
    private var lastSent = Long.MIN_VALUE / 2
    private var now = 0L
    private var cancelTail: (() -> Unit)? = null
    private var tailEpoch = 0L

    override fun advance(timeMillis: Long) { now = timeMillis; out.advance(timeMillis) }

    override fun move(dx: Double, dy: Double) { moveX += dx; moveY += dy; flushIfDue() }

    override fun scroll(dx: Double, dy: Double, phase: TrackpadScrollPhase) {
        when (phase) {
            TrackpadScrollPhase.CHANGE -> { scrollX += dx; scrollY += dy; flushIfDue() }
            else -> {
                flush()
                bounded(dx, dy) { x, y, first ->
                    out.scroll(x, y, if (first) phase else TrackpadScrollPhase.CHANGE)
                }
                lastSent = now
            }
        }
    }

    override fun button(button: TrackpadButton, down: Boolean) { flush(); out.button(button, down) }
    override fun click(button: TrackpadButton) { flush(); out.click(button) }
    override fun menuRequested() { flush(); out.menuRequested() }
    override fun unsupported(fingers: Int) { flush(); out.unsupported(fingers) }
    override fun gestureEnded() { flush(); out.gestureEnded() }

    override fun discardPending() {
        stopTail(); moveX = 0.0; moveY = 0.0; scrollX = 0.0; scrollY = 0.0; out.discardPending()
    }

    override fun cancelled() { out.cancelled() }

    private fun stopTail() { tailEpoch++; cancelTail?.invoke(); cancelTail = null }
    private fun flushIfDue() {
        val remaining = minIntervalMillis - (now - lastSent)
        if (remaining <= 0) flush()
        else if (cancelTail == null) {
            val epoch = tailEpoch
            cancelTail = schedule(remaining) {
                if (epoch == tailEpoch) { now = maxOf(now, lastSent + minIntervalMillis); flush() }
            }
        }
    }

    private fun bounded(dx: Double, dy: Double, emit: (Double, Double, Boolean) -> Unit) {
        require(dx.isFinite() && dy.isFinite())
        var x = dx; var y = dy; var first = true
        do {
            val partX = x.coerceIn(-4096.0, 4096.0); val partY = y.coerceIn(-4096.0, 4096.0)
            emit(partX, partY, first); first = false
            x -= partX; y -= partY
        } while (x != 0.0 || y != 0.0)
    }

    fun flush() {
        stopTail()
        if (moveX != 0.0 || moveY != 0.0) {
            val x = moveX; val y = moveY; moveX = 0.0; moveY = 0.0
            bounded(x, y) { dx, dy, _ -> out.move(dx, dy) }; lastSent = now
        }
        if (scrollX != 0.0 || scrollY != 0.0) {
            val x = scrollX; val y = scrollY; scrollX = 0.0; scrollY = 0.0
            bounded(x, y) { dx, dy, _ -> out.scroll(dx, dy, TrackpadScrollPhase.CHANGE) }; lastSent = now
        }
    }
}
