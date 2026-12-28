package local.androidrelay.companion.product.v4

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.RectF
import android.graphics.Shader
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.GestureDetector
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.*
import local.androidrelay.companion.product.send.PhotoItem
import local.androidrelay.companion.product.send.PictureLoader
import local.androidrelay.companion.product.send.SendWords
import local.androidrelay.companion.product.send.SentPhotos
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.hypot

internal object V4PhotoLook {
    enum class End { SEND, CLOSE, STAY, NEXT, BEFORE }

    const val FAR = 90f
    const val FAST = 500f
    private const val UP = 110f
    private const val START = 24f
    private const val TURN = 400f

    fun fitsBars(headBottom: Int, toolsTop: Int, gap: Float, target: Int) =
        toolsTop - gap - headBottom >= target

    fun upright(y: Float, speed: Float) = when {
        y < -UP || speed < -FAST && y < -START -> End.SEND
        y > FAR || speed > FAST && y > START -> End.CLOSE
        else -> End.STAY
    }

    fun sideways(x: Float, speed: Float, first: Boolean, last: Boolean) = when {
        !last && (x < -FAR || speed < -TURN) -> End.NEXT
        !first && (x > FAR || speed > TURN) -> End.BEFORE
        else -> End.STAY
    }
}

internal class V4PhotoUpdates(private val reload: Runnable, private val viewing: () -> Boolean) {
    private var pending: Runnable? = null

    fun defer(task: Runnable = reload): Boolean {
        if (!viewing()) return false
        if (pending !== reload) pending = task
        return true
    }

    fun clear() { pending = null }

    fun closed() {
        val task = pending
        clear()
        task?.run()
    }
}

@SuppressLint("ViewConstructor")
internal class V4PhotoViewer(
    private val activity: Activity,
    private val ui: ProductComponents,
    private val desk: V4PhotoDesk,
    private val scene: ProductSendScene,
    private val pictures: PictureLoader<PhotoItem>,
    private val strip: V4PhotoStrip,
    reload: Runnable,
) : FrameLayout(activity) {
    val updates = V4PhotoUpdates(reload) { parent != null }
    private enum class Way { UNKNOWN, SIDE, UPRIGHT, PAN, DONE }

    private val theme = ui.theme
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newFixedThreadPool(2)
    private val decor get() = activity.window.decorView as ViewGroup
    private val dark = View(activity).apply { setBackgroundColor(MacPalette.BLACK); alpha = 0f }
    private val big = Picture(activity)
    private val taken = ui.text("", ProductType.VALUE, MacPalette.ON_VEIL, strong = true).apply { gravity = Gravity.CENTER; maxLines = 2 }
    private val sent = ui.text("", ProductType.CAPTION, MacPalette.ASLEEP_WORDS).apply { gravity = Gravity.CENTER; maxLines = 2 }
    private val pick = ProductPickBox(activity, theme).apply { setOnClickListener { choose() } }
    private val head = LinearLayout(activity).apply {
        gravity = Gravity.CENTER_VERTICAL
        addView(ui.iconButton("close", UiText.text("닫기"), MacPalette.ON_VEIL) { shut() }, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
        addView(ui.column().apply { addView(taken); addView(sent) }, LinearLayout.LayoutParams(0, -2, 1f))
        addView(pick, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
    }
    private val film = V4PhotoFilm(activity, ui, desk, pictures, { strip.near() }) { turn(it) }
    private val go = ui.text("", ProductType.VALUE, MacPalette.BUTTON_WORDS, strong = true).apply {
        gravity = Gravity.CENTER
        minHeight = theme.dp(52)
        isFocusable = true
        background = theme.ripple(MacPalette.BUTTON, 14)
        setOnClickListener { send() }
        accessibilityDelegate = object : AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.Button"
            }
        }
    }
    private val low = ui.column().apply {
        addView(film, LinearLayout.LayoutParams(-1, theme.dp(V4PhotoFilm.TALL)).apply { bottomMargin = theme.dp(12) })
        addView(go, LinearLayout.LayoutParams(-1, -2).apply { marginStart = theme.dp(16); marginEnd = theme.dp(16) })
    }
    private val large = HashMap<Long, Bitmap>()
    private val asked = HashSet<Long>()
    private var photo: PhotoItem? = null
    private var bars = true
    private var zoom = 1f
    private var peeking = false
    private var run: ValueAnimator? = null
    private var sliding = false
    private val trail = V4Trail()
    private var first = V4PhotoPush.Point(0f, 0f, 0)
    private var start = RectF()
    private var side = 0f
    private var way = Way.UNKNOWN
    val open: Boolean get() = photo != null
    val shown: PhotoItem? get() = photo

    private val taps = GestureDetector(activity, object : GestureDetector.SimpleOnGestureListener() {
        override fun onSingleTapUp(event: MotionEvent): Boolean {
            if (!big.place.contains(event.x, event.y) && !onHead(event)) shut()
            return true
        }

        override fun onSingleTapConfirmed(event: MotionEvent): Boolean {
            if (open && big.place.contains(event.x, event.y)) bare(bars)
            return true
        }

        override fun onDoubleTap(event: MotionEvent): Boolean {
            if (!open || !big.place.contains(event.x, event.y)) return false
            way = Way.DONE
            if (zoom > 1f) fit() else grow(DOUBLE, event.x, event.y)
            return true
        }
    }, main).apply { setIsLongpressEnabled(false) }
    private val pinch = ScaleGestureDetector(activity, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScaleBegin(detector: ScaleGestureDetector): Boolean {
            if (way == Way.UPRIGHT) return false
            stopRun()
            big.shift = 0f
            way = Way.DONE
            return true
        }

        override fun onScale(detector: ScaleGestureDetector): Boolean {
            val by = (zoom * detector.scaleFactor).coerceIn(LEAST, MOST) / zoom
            zoom *= by
            big.place = scaled(big.place, by, detector.focusX, detector.focusY)
            return true
        }

        override fun onScaleEnd(detector: ScaleGestureDetector) { if (zoom <= 1.02f) fit() else slide(held(big.place), BACK_MS) }
    }, main)

    init {
        addView(dark, LayoutParams(-1, -1))
        addView(big, LayoutParams(-1, -1))
        addView(head, LayoutParams(-1, -2, Gravity.TOP))
        addView(low, LayoutParams(-1, -2, Gravity.BOTTOM))
        accessibilityPaneTitle = UiText.text("사진")
        head.addOnLayoutChangeListener { _, _, _, _, bottom, _, _, _, was -> if (was > 0 && bottom != was) post(::refit) }
    }

    fun show(next: PhotoItem) {
        if (open || desk.stage == null) return
        photo = next
        zoom = 1f
        big.shift = 0f
        decor.addView(this, ViewGroup.LayoutParams(-1, -1))
        bringToFront()
        behind(false)
        scene.bars.hold(this)
        val edges = rootWindowInsets?.let { ProductInsets.edges(it) }
        head.setPadding(theme.dp(4) + (edges?.left ?: 0), edges?.top ?: 0, theme.dp(4) + (edges?.right ?: 0), 0)
        low.setPadding(edges?.left ?: 0, 0, edges?.right ?: 0, (edges?.bottom ?: 0) + theme.dp(16))
        for (view in listOf(head, low)) {
            view.animate().cancel()
            view.visibility = INVISIBLE
            view.alpha = 0f
        }
        film.show(strip.photos, next)
        val from = cell(next)
        strip.look(next.uri)
        big.round = theme.px(ROUND)
        big.place = from
        draw()
        fade(dark, 1f, DARK_MS)
    }

    fun back(): Boolean {
        if (!open) return false
        shut()
        return true
    }

    fun stop() {
        updates.clear()
        if (!open) return
        stopRun()
        peek(false)
        close()
    }

    fun destroy() {
        stop()
        worker.shutdownNow()
    }

    fun refresh() { if (open) draw() }

    fun extend() {
        if (!open || film.photos.size == strip.photos.size) return
        film.show(strip.photos, hold = true)
        draw()
    }

    private fun refit() { if (open && !sliding && way == Way.UNKNOWN && zoom == 1f) big.place = fitted() }

    private fun place() = photo?.let { strip.placeOf(it.uri) } ?: -1

    private fun near(by: Int) = place().takeIf { it >= 0 }?.let { strip.photos.getOrNull(it + by) }

    private fun picture(of: PhotoItem?) = of?.let { large[it.id] ?: pictures.kept(it) }

    private fun draw() {
        val now = photo ?: return
        big.show(picture(now), picture(near(-1)), picture(near(1)))
        val at = SentPhotos.now.sentAt(now)?.takeIf { SentPhotos.now.state(now) == SentPhotos.State.SENT }
        val words = SendWords.moment(activity, now.at)
        val room = decor.width - head.paddingLeft - head.paddingRight - 2 * theme.dp(48)
        taken.text = if (taken.paint.measureText(words) <= room) words else SendWords.moment(activity, now.at, "\n")
        big.contentDescription = UiText.format("사진, {0}", words)
        sent.text = at?.let { SendWords.sentAt(activity, it) }.orEmpty()
        sent.visibility = if (at == null) GONE else VISIBLE
        go.text = UiText.text(if (at == null) "Mac으로 보내기" else "Mac으로 다시 보내기")
        pick.show(now.uri in desk.chosen)
        film.mark(now)
        listOfNotNull(now, near(-1), near(1)).forEach(::load)
    }

    private fun load(item: PhotoItem) {
        if (item.id in large || !asked.add(item.id)) return
        val room = maxOf(decor.width, decor.height).coerceAtLeast(1)
        if (worker.isShutdown) return
        worker.execute {
            val picture = runCatching {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(activity.contentResolver, item.uri)) { decoder, info, _ ->
                    val by = room.toFloat() / maxOf(info.size.width, info.size.height)
                    if (by < 1f) decoder.setTargetSize((info.size.width * by).toInt().coerceAtLeast(1), (info.size.height * by).toInt().coerceAtLeast(1))
                }
            }.getOrNull()
            main.post {
                asked -= item.id
                val here = listOfNotNull(photo, near(-1), near(1)).map { it.id }
                if (!open || picture == null || item.id !in here) return@post
                large.keys.retainAll(here.toSet())
                large[item.id] = picture
                big.show(picture(photo), picture(near(-1)), picture(near(1)))
                if (item.id == photo?.id && run == null && way == Way.UNKNOWN && zoom == 1f) big.place = fitted()
            }
        }
    }

    private fun cell(of: PhotoItem): RectF {
        val spot = strip.placeOf(of.uri)?.let(strip::spot) ?: RectF(0f, 0f, theme.px(72f), theme.px(72f))
        val at = scene.where(strip)
        return spot.apply { offset(at.x, at.y) }
    }

    private val fitsBars get() = V4PhotoLook.fitsBars(head.bottom, low.top, theme.px(12f), theme.dp(ProductTheme.MIN_TARGET_DP))

    private fun fitted(shape: Float = big.shape): RectF {
        val inset = bars && fitsBars
        val top = if (inset) head.bottom.toFloat() else 0f
        val room = (if (inset) low.top - theme.px(12f) else height.toFloat()) - top
        val wide = minOf(width.toFloat(), room * shape)
        val tall = wide / shape
        val x = width / 2f
        val y = top + room / 2f
        return RectF(x - wide / 2, y - tall / 2, x + wide / 2, y + tall / 2)
    }

    private fun scaled(from: RectF, by: Float, x: Float, y: Float) = RectF(x + (from.left - x) * by, y + (from.top - y) * by, x + (from.right - x) * by, y + (from.bottom - y) * by)

    private fun held(place: RectF): RectF {
        fun side(from: Float, to: Float, room: Float) = when {
            to - from <= room -> (room - to - from) / 2f
            from > 0f -> -from
            to < room -> room - to
            else -> 0f
        }
        return RectF(place).apply { offset(side(left, right, this@V4PhotoViewer.width.toFloat()), side(top, bottom, this@V4PhotoViewer.height.toFloat())) }
    }

    private fun fit() {
        zoom = 1f
        slide(fitted(), BACK_MS)
    }

    private fun grow(to: Float, x: Float, y: Float) {
        zoom = to
        slide(held(scaled(big.place, to, x, y)), BACK_MS)
    }

    private fun bare(on: Boolean) {
        if (zoom > 1f) return
        bars = !on
        showBars(bars)
        fit()
    }

    private fun showBars(on: Boolean) = listOf(head, low).forEach { view ->
        if (on) view.visibility = VISIBLE
        view.animate().cancel()
        if (!ProductMotion.on) { view.alpha = if (on) 1f else 0f; view.visibility = if (on) VISIBLE else INVISIBLE }
        else view.animate().alpha(if (on) 1f else 0f).setDuration(BARS_MS).withEndAction { if (!on) view.visibility = INVISIBLE }.start()
    }

    private fun choose() {
        val now = photo?.uri ?: return
        if (!desk.chosen.add(now)) desk.chosen.remove(now)
        performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
        desk.changed()
        draw()
    }

    private fun turn(to: PhotoItem) {
        if (to == photo) return
        stopRun()
        photo = to
        zoom = 1f
        big.shift = 0f
        strip.look(to.uri)
        draw()
        big.place = fitted()
    }

    private fun step(by: Int) {
        val next = near(by) ?: return
        val left = big.shift + by * big.pitch
        turn(next)
        big.shift = left
        run(TURN_MS, { big.shift = left * (1f - it) })
    }

    private fun send() {
        val now = photo ?: return
        post(now, 0f, 0f)
    }

    private fun post(now: PhotoItem, speedX: Float, speedY: Float): Boolean {
        val stage = desk.stage ?: return false
        val picture = picture(now)
        val from = RectF(big.place).apply { offset(big.shift, 0f) }
        val shareable = desk.mayShare()
        if (!desk.send(listOf(now.uri))) {
            if (shareable) return false
            shut()
            return true
        }
        stopRun()
        desk.showStage()
        peeking = false
        val spot = ProductSendSpot(from.centerX(), from.centerY(), from.width(), from.height())
        scene.launch(stage, listOf(ProductSendCard(picture, PointF(spot.x, spot.y))), 1, spot, held = 1f, speedX = speedX, speedY = speedY, lit = true)
        big.visibility = INVISIBLE
        leave()
        return true
    }

    private fun shut() {
        val now = photo ?: return
        peek(false)
        strip.placeOf(now.uri)?.let(strip::reveal)
        val to = cell(now)
        val round = theme.px(ROUND)
        leave { slide(to, SHUT_MS, round, it) }
    }

    private fun leave(move: (() -> Unit) -> Unit = { done -> if (ProductMotion.on) postDelayed(done, DARK_MS) else done() }) {
        photo = null
        way = Way.DONE
        showBars(false)
        fade(dark, 0f, DARK_MS)
        move { if (photo == null) close() }
    }

    private fun close() {
        photo = null
        stopRun()
        large.clear()
        big.show(null, null, null)
        big.visibility = VISIBLE
        strip.look(null)
        if (parent == null) return
        scene.bars.free(this)
        behind(true)
        decor.removeView(this)
        updates.closed()
    }

    private fun behind(on: Boolean) {
        val page = activity.findViewById<ViewGroup>(android.R.id.content) ?: return
        page.importantForAccessibility = if (on) IMPORTANT_FOR_ACCESSIBILITY_AUTO else IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        page.descendantFocusability = if (on) FOCUS_BEFORE_DESCENDANTS else FOCUS_BLOCK_DESCENDANTS
    }

    private fun peek(on: Boolean) {
        if (peeking == on) return
        val stage = desk.stage ?: return
        peeking = on
        if (on) { scene.peek(stage); bringToFront() } else scene.unpeek()
    }

    private fun onHead(event: MotionEvent) = bars && event.y < head.bottom

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) begin(event)
        return false
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!open) return true
        pinch.onTouchEvent(event)
        taps.onTouchEvent(event)
        if (!open) return true
        when (event.actionMasked) {
            MotionEvent.ACTION_POINTER_DOWN -> if (way == Way.UPRIGHT || way == Way.SIDE) { settle(cut = true); way = Way.DONE }
            MotionEvent.ACTION_MOVE -> if (!pinch.isInProgress && event.pointerCount == 1) move(point(event))
            MotionEvent.ACTION_UP -> { trail.add(point(event)); settle(cut = false) }
            MotionEvent.ACTION_CANCEL -> settle(cut = true)
        }
        return true
    }

    private fun point(event: MotionEvent) = V4PhotoPush.Point(event.x, event.y, event.eventTime)

    private fun begin(event: MotionEvent) {
        first = point(event)
        trail.start(first)
        way = Way.UNKNOWN
    }

    private fun move(at: V4PhotoPush.Point) {
        val last = trail.last ?: at
        trail.add(at)
        val x = at.x - first.x
        val y = at.y - first.y
        if (way == Way.UNKNOWN) {
            if (hypot(x, y) < theme.px(SLOP)) return
            stopRun()
            way = if (zoom > 1f) Way.PAN else if (abs(x) > abs(y)) Way.SIDE else Way.UPRIGHT
            side = big.shift
            if (way != Way.SIDE) {
                big.place = RectF(big.place).apply { offset(side, 0f) }
                big.shift = 0f
            }
            start = RectF(big.place)
            if (way == Way.UPRIGHT) showBars(false)
        }
        when (way) {
            Way.SIDE -> {
                val to = side + x
                big.shift = if (near(if (to < 0) 1 else -1) == null) to / 3f else to
            }
            Way.UPRIGHT -> {
                val share = (abs(y) / theme.px(PULLED)).coerceAtMost(1f)
                big.place = scaled(start, 1f - (if (y < 0) RISE else DROP) * share, start.centerX(), start.centerY()).apply { offset(x, y) }
                dark.animate().cancel()
                dark.alpha = 1f - share
                peek(y < 0)
            }
            Way.PAN -> pan(at.x - last.x, at.y - last.y, y)
            else -> Unit
        }
    }

    private fun pan(x: Float, y: Float, pulled: Float) {
        val next = RectF(big.place).apply { offset(x, y) }
        val kept = held(next)
        if (kept.top < next.top && y > 0 && start.top >= -1f && pulled > theme.px(FREE)) {
            way = Way.DONE
            fit()
            return
        }
        big.place = kept
    }

    private fun settle(cut: Boolean) {
        val at = trail.last ?: first
        val x = at.x - first.x
        val y = at.y - first.y
        val unit = theme.px(1f)
        when (way) {
            Way.SIDE -> when (if (cut) V4PhotoLook.End.STAY else V4PhotoLook.sideways(x / unit, trail.speedX / unit, near(-1) == null, near(1) == null)) {
                V4PhotoLook.End.NEXT -> step(1)
                V4PhotoLook.End.BEFORE -> step(-1)
                else -> { val from = big.shift; run(BACK_MS, { big.shift = from * (1f - it) }) }
            }
            Way.UPRIGHT -> {
                val end = if (cut) V4PhotoLook.End.STAY else V4PhotoLook.upright(y / unit, trail.speedY / unit)
                val now = photo
                if (end == V4PhotoLook.End.CLOSE) shut()
                else if (end != V4PhotoLook.End.SEND || now == null || !post(now, trail.speedX, trail.speedY)) {
                    peek(false)
                    if (bars) showBars(true)
                    fade(dark, 1f, BARS_MS)
                    slide(fitted(), BACK_MS)
                }
            }
            else -> Unit
        }
        way = Way.UNKNOWN
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        if (!open) return
        if (!isLaidOut) {
            bars = fitsBars
            if (bars) showBars(true)
            slide(fitted(), OPEN_MS)
        } else if (changed) {
            zoom = 1f
            if (bars && !fitsBars) {
                bars = false
                showBars(false)
            }
            big.place = fitted()
        }
    }

    private fun slide(to: RectF, ms: Long, round: Float = 0f, done: () -> Unit = {}) {
        val from = RectF(big.place)
        val was = big.round
        run(ms, {
            fun mix(a: Float, b: Float) = a + (b - a) * it
            big.round = mix(was, round)
            big.place = RectF(mix(from.left, to.left), mix(from.top, to.top), mix(from.right, to.right), mix(from.bottom, to.bottom))
        }) {
            sliding = false
            done()
        }
        sliding = run != null
    }

    private fun run(ms: Long, step: (Float) -> Unit, done: () -> Unit = {}) {
        stopRun()
        if (!ProductMotion.on) { step(1f); done(); return }
        run = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = ms
            interpolator = ProductMotion.look
            addUpdateListener { step(it.animatedValue as Float) }
            addListener(object : AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: Animator) { if (run === animation) { run = null; done() } }
            })
            start()
        }
    }

    private fun stopRun() {
        val old = run
        run = null
        sliding = false
        old?.cancel()
    }

    private fun fade(view: View, to: Float, ms: Long) {
        view.animate().cancel()
        if (ProductMotion.on) view.animate().alpha(to).setDuration(ms).start() else view.alpha = to
    }

    private inner class Picture(context: Context) : View(context) {
        private inner class Sheet(val picture: Bitmap?) {
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
                if (picture == null) color = theme.tile else shader = BitmapShader(picture, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
            }
        }

        private var now = Sheet(null)
        private var before: Sheet? = null
        private var after: Sheet? = null
        private val turn = Matrix()
        val shape: Float get() = now.picture?.let { it.width.toFloat() / it.height } ?: 1f
        val pitch: Float get() = width + theme.px(16f)
        var round = 0f
        var shift = 0f
            set(value) { field = value; invalidate() }
        var place = RectF()
            set(value) { field = value; invalidate() }

        fun show(now: Bitmap?, before: Bitmap?, after: Bitmap?) {
            if (this.now.picture !== now) this.now = Sheet(now)
            if (this.before?.picture !== before) this.before = before?.let(::Sheet)
            if (this.after?.picture !== after) this.after = after?.let(::Sheet)
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            sheet(canvas, now, place, shift, round)
            if (shift > 0f) before?.let { sheet(canvas, it, resting(it), shift - pitch, 0f) }
            if (shift < 0f) after?.let { sheet(canvas, it, resting(it), shift + pitch, 0f) }
        }

        private fun resting(sheet: Sheet): RectF {
            val shape = sheet.picture?.let { it.width.toFloat() / it.height } ?: 1f
            return fitted(shape)
        }

        private fun sheet(canvas: Canvas, sheet: Sheet, at: RectF, by: Float, round: Float) {
            sheet.picture?.let { picture ->
                val scale = maxOf(at.width() / picture.width, at.height() / picture.height)
                turn.setScale(scale, scale)
                turn.postTranslate(at.centerX() + by - picture.width * scale / 2f, at.centerY() - picture.height * scale / 2f)
                sheet.paint.shader?.setLocalMatrix(turn)
            }
            canvas.drawRoundRect(at.left + by, at.top, at.right + by, at.bottom, round, round, sheet.paint)
        }

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            info.className = "android.widget.ImageView"
            if (near(1) != null) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
            if (near(-1) != null) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
        }

        override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
            val next = when (action) {
                AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> near(1)
                AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> near(-1)
                else -> return super.performAccessibilityAction(action, arguments)
            } ?: return false
            turn(next)
            return true
        }
    }

    private companion object {
        const val ROUND = 5f
        const val SLOP = 8f
        const val PULLED = 180f
        const val RISE = .62f
        const val DROP = .45f
        const val FREE = 40f
        const val LEAST = .8f
        const val MOST = 5f
        const val DOUBLE = 2.5f
        const val OPEN_MS = 320L
        const val SHUT_MS = 280L
        const val BACK_MS = 220L
        const val TURN_MS = 220L
        const val DARK_MS = 240L
        const val BARS_MS = 180L
    }
}

@SuppressLint("ViewConstructor")
internal class V4PhotoFilm(
    context: Context,
    ui: ProductComponents,
    private val desk: V4PhotoDesk,
    pictures: PictureLoader<PhotoItem>,
    more: () -> Unit,
    private val turn: (PhotoItem) -> Unit,
) : V4PhotoField(context, ui, pictures, more,
    V4PhotoPlaces(ui.theme.dp(ProductTheme.MIN_TARGET_DP).toFloat(), 0f, 0f, ui.theme.px(84f)), ProductPhotoCell.Look.FILM) {
    private val theme = ui.theme
    private val trail = V4Trail()
    private var startX = 0f
    private var dragging = false
    private var now: PhotoItem? = null

    override fun make() = super.make().apply { setOnClickListener { (it.tag as? PhotoItem)?.let(turn) } }

    fun show(photos: List<PhotoItem>, at: PhotoItem) {
        now = at
        show(photos, hold = false)
        placeOf(at.uri)?.let { center(it, false) }
    }

    fun mark(at: PhotoItem) {
        val moved = now != at
        now = at
        mark(desk.chosen)
        if (moved) placeOf(at.uri)?.let { center(it, ProductMotion.on) }
    }

    override fun dress(cell: ProductPhotoCell) {
        super.dress(cell)
        cell.frame(cell.tag == now)
    }

    override fun onSizeChanged(width: Int, height: Int, oldWidth: Int, oldHeight: Int) {
        super.onSizeChanged(width, height, oldWidth, oldHeight)
        places.side = (width - places.strip) / 2f
        now?.let { placeOf(it.uri) }?.let { center(it, false) }
    }

    override fun onInterceptTouchEvent(event: MotionEvent) = true

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val at = V4PhotoPush.Point(event.x, event.y, event.eventTime)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                startX = event.x
                dragging = halt()
                trail.start(at)
            }
            MotionEvent.ACTION_MOVE -> {
                val last = trail.last ?: at
                trail.add(at)
                if (!dragging && abs(event.x - startX) > theme.px(8f)) dragging = true
                if (dragging) drag(at.x - last.x)
            }
            MotionEvent.ACTION_UP -> {
                trail.add(at)
                if (dragging) fling(trail.speedX) else under(event.x, event.y)?.performClick()
            }
        }
        return true
    }

    companion object { const val TALL = 52 }
}
