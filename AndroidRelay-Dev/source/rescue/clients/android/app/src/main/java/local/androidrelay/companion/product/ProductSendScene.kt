package local.androidrelay.companion.product

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Outline
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.Shader
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.ViewTreeObserver
import android.view.animation.LinearInterpolator
import android.view.animation.PathInterpolator
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.roundToInt

internal class ProductSendCard(@Volatile var picture: Bitmap?, val from: PointF? = null)

internal class ProductSendSpot(val x: Float, val y: Float, val wide: Float, val tall: Float)

internal class ProductSendPath(private val x: Float, private val y: Float, private val speedX: Float, private val speedY: Float) {
    private val far = hypot(x, y).coerceAtLeast(1f)

    fun x(at: Float) = left(x, speedX, at)

    fun y(at: Float) = left(y, speedY, at)

    fun gone(at: Float) = 1f - (hypot(x(at), y(at)) / far).coerceAtMost(1f)

    private fun left(from: Float, speed: Float, at: Float) = (from + (speed + PULL * from) * at) * exp(-PULL * at)

    companion object {
        const val LAST = 1.2f
        const val THERE = .99f
        private const val PULL = 12.5f
        private const val FULL = .5f

        fun filled(from: Float, gone: Float): Float {
            val left = 1f - (gone / FULL).coerceIn(0f, 1f)
            return from + (1f - from) * (1f - left * left)
        }

        fun smooth(from: Float, to: Float, at: Float): Float {
            val x = ((at - from) / (to - from)).coerceIn(0f, 1f)
            return x * x * x * (x * (6f * x - 15f) + 10f)
        }
    }
}

internal class ProductSendScene(private val activity: Activity, private val ui: ProductBasicParts) : FrameLayout(activity) {
    data class Words(val ask: String, val go: String)

    private val theme = ui.theme
    private val tall = size(LOOK.glass.height()).toFloat()
    private val main = Handler(Looper.getMainLooper())
    private val decor get() = activity.window.decorView as ViewGroup
    private val dark = View(activity).apply { setBackgroundColor(MacPalette.BLACK); alpha = 0f }
    private val mac = ProductMacPicture(activity, theme, ProductMacPicture.Look.STAGE, OVER).apply {
        pivotX = 0f
        pivotY = 0f
        scaleX = 1f / OVER
        scaleY = 1f / OVER
    }
    private val dim = ProductMacShade(activity, theme)
    private val cable = ProductMacCable(activity, theme)
    private val asleep = View(activity).apply { setBackgroundColor(MacPalette.ASLEEP); visibility = GONE }
    private val veil = View(activity).apply { setBackgroundColor(MacPalette.BLACK); alpha = 0f }
    private val fill = FrameLayout(activity).apply {
        setBackgroundColor(theme.accent)
        addView(View(activity).apply { setBackgroundColor(MacPalette.ON_VEIL); alpha = EDGE }, LayoutParams(-1, theme.dp(2), Gravity.TOP))
    }
    private val asking = say(ProductType.VALUE)
    private val ask = FrameLayout(activity).apply {
        addView(ProductGlyphView(activity, "photo", MacPalette.ON_VEIL), LayoutParams(theme.dp(28), theme.dp(28), Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply { topMargin = theme.dp(34) })
        addView(asking, LayoutParams(-1, -1).apply { setMargins(theme.dp(8), theme.dp(68), theme.dp(8), theme.dp(8)) })
        alpha = 0f
    }
    private val go = say(ProductType.NAME).apply { gravity = Gravity.CENTER; alpha = 0f }
    private val land = ImageView(activity).apply { scaleType = ImageView.ScaleType.CENTER_CROP; visibility = GONE }
    private val edge = View(activity).apply {
        background = theme.rounded(android.graphics.Color.TRANSPARENT, 7).apply { setStroke(theme.dp(2), MacPalette.ON_VEIL) }
        alpha = 0f
    }
    private val glass = FrameLayout(activity).apply {
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) = outline.setRoundRect(0, 0, view.width, view.height, theme.dp(7).toFloat())
        }
        listOf(dim, asleep, veil, fill).forEach { addView(it, LayoutParams(-1, -1)) }
        addView(ask, LayoutParams(-1, -1))
        addView(go, LayoutParams(-1, -1).apply { setMargins(theme.dp(8), 0, theme.dp(8), 0) })
        addView(land, LayoutParams(-1, -1))
        addView(edge, LayoutParams(-1, -1))
    }
    private val lid = FrameLayout(activity).apply {
        clipChildren = false
        val place = mac.over(theme.px(1f))
        addView(cable, LayoutParams(-1, -1))
        addView(mac)
        addView(glass, LayoutParams(place.width(), place.height()).apply { leftMargin = place.left; topMargin = place.top })
        pivotX = theme.px(LOOK.width / 2f)
        pivotY = theme.px(PIVOT)
    }
    private val seat = FrameLayout(activity).apply { clipChildren = false; addView(lid) }
    private val desk = FrameLayout(activity).apply { clipChildren = false }
    private val arrows = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        repeat(ARROWS) { addView(ProductGlyphView(activity, "up", MacPalette.ON_VEIL, ProductGlyphs.STROKE_CHECK), LinearLayout.LayoutParams(theme.dp(26), theme.dp(20))) }
        alpha = 0f
    }
    private val back = ui.text(UiText.text("여기로 되돌리면 보내지 않아요"), ProductType.CAPTION, MacPalette.ON_VEIL, strong = true).apply { alpha = 0f }
    private val climb = ValueAnimator.ofFloat(0f, 1f).apply {
        duration = CLIMB_MS
        repeatCount = ValueAnimator.INFINITE
        interpolator = LinearInterpolator()
        addUpdateListener { time -> repeat(ARROWS) { arrows.getChildAt(it).alpha = glow((time.animatedFraction + it * CLIMB_STEP) % 1f) } }
    }
    private val follow = ViewTreeObserver.OnPreDrawListener { place(); true }
    private val flights = LinkedHashSet<Flight>()
    private var stage: ProductMacStage? = null
    private var top = 0f
    private var turn = 0
    private var pace = 1f
    val bars = ProductBars(activity)
    var closed: () -> Unit = {}
    private var boxed = false

    init {
        clipChildren = false
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        addView(dark, LayoutParams(-1, -1))
        desk.addView(seat, LayoutParams(size(LOOK.width), size(LOOK.height)))
        addView(desk, LayoutParams(-1, -1))
        addView(arrows, LayoutParams(-2, -2))
        addView(back, LayoutParams(-2, -2))
        mac.turned = { shut ->
            glass.visibility = if (shut == 0f) VISIBLE else INVISIBLE
            cable.look(shut)
        }
    }

    val open: Boolean get() = parent != null

    fun lift(on: ProductMacStage, cards: List<ProductSendCard>, count: Int, at: ProductSendSpot, words: Words, title: PointF?, line: Float, hurried: Boolean = false): Flight {
        begin(on)
        asking.text = words.ask
        go.text = words.go
        boxed = title == null
        back.background = if (title == null) theme.rounded(MacPalette.SHADE, 10) else null
        back.setPadding(if (title == null) theme.dp(12) else 0, theme.dp(6), if (title == null) theme.dp(12) else 0, theme.dp(6))
        back.measure(0, 0)
        back.translationX = title?.x ?: ((decor.width - back.measuredWidth) / 2f)
        back.translationY = (title?.y ?: line) - theme.dp(6)
        shade(DARK, LIGHT_MS, if (hurried) WAIT_MS else 0L)
        dim.light(1f, time(LIGHT_MS))
        fadeTo(veil, VEIL, LIGHT_MS)
        fadeTo(ask, 1f, WORDS_MS)
        fadeTo(arrows, if (boxed) 0f else 1f, WORDS_MS)
        if (boxed) climb.cancel() else if (ProductMotion.on) climb.start() else repeat(ARROWS) { arrows.getChildAt(it).alpha = STILL }
        zoom(LIFTED, LIFTED_DROP, 360, ProductMotion.spring)
        return flight(cards, count, at).apply { ghost.gather(time(GATHER_MS)); ghost.grow(HELD, time(140)) }
    }

    fun launch(on: ProductMacStage?, cards: List<ProductSendCard>, count: Int, at: ProductSendSpot, kind: MacKind = MacKind.LAPTOP,
        held: Float = HELD, speedX: Float = 0f, speedY: Float = 0f, lit: Boolean = false, paper: Bitmap? = null): Flight {
        val first = !open
        begin(on)
        if (on == null) {
            mac.kind = kind
            mac.wear(paper, false)
        }
        if (lit) { dark.animate().cancel(); dark.alpha = DARK } else shade(DARK, NIGHT_MS, 0)
        dim.light(1f, time(LIGHT_MS))
        quiet()
        if (on == null && first) appear()
        zoom(OVER, OVER_DROP, 480, ProductMotion.launch)
        performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
        return flight(cards, count, at).apply { over = true; fly(speedX, speedY, held) }
    }

    fun peek(on: ProductMacStage) {
        begin(on)
        shade(DARK, PEEK_MS, 0)
        dim.light(1f, time(LIGHT_MS))
        quiet()
        zoom(OVER, OVER_DROP, 360, ProductMotion.curve)
    }

    fun unpeek() {
        shade(0f, PEEK_MS, 0)
        zoom(1f, 0f, 300, ProductMotion.curve)
        stage?.let { dim.light(it.level, time(BACK_MS)) }
        after(300) { close() }
    }

    fun stop() {
        turn++
        flights.toList().forEach { it.drop() }
        close()
    }

    private fun begin(on: ProductMacStage?) {
        turn++
        pace = ProductSendPace.of(activity)
        main.removeCallbacksAndMessages(null)
        if (stage !== on) letGo()
        stage = on
        val shut = on?.shut ?: 0f
        on?.hold()
        if (on != null) {
            mac.kind = on.kind
            mac.wear(on.paper, false)
            asleep.visibility = if (on.sleeping) VISIBLE else GONE
            on.alpha = 0f
        }
        land.visibility = GONE
        if (!open) {
            dim.light(on?.level ?: 1f, 0)
            cable.show(on?.plugged ?: ProductMacCable.Power.NONE, false)
            mac.jump(shut)
            desk.alpha = 1f
            fill.translationY = tall
            decor.addView(this, ViewGroup.LayoutParams(-1, -1))
            viewTreeObserver.addOnPreDrawListener(follow)
            bars.hold(this)
            mac.fold(false, ProductMacPicture.LIFT)
        }
        bringToFront()
        place()
    }

    private fun appear() {
        top = theme.px(TOP)
        desk.alpha = 0f
        lid.scaleX = limited(APPEAR)
        lid.scaleY = lid.scaleX
        lid.translationY = theme.px(OVER_DROP)
        fadeTo(desk, 1f, LIGHT_MS)
    }

    private fun place() {
        val on = stage
        if (on == null || !on.isAttachedToWindow) {
            if (on == null) {
                seat.translationX = (decor.width - size(LOOK.width)) / 2f
                seat.translationY = top + insetTop()
            }
            return
        }
        val spot = where(on)
        seat.translationX = spot.x
        seat.translationY = spot.y
    }

    private fun insetTop() = rootWindowInsets?.let { ProductInsets.edges(it).top }?.toFloat() ?: 0f

    private fun flight(cards: List<ProductSendCard>, count: Int, at: ProductSendSpot): Flight {
        val start = PointF(at.x, at.y)
        val ghost = ProductSendGhost(activity, ui, cards.take(MOST), count, size(LOOK.glass.width() * wide()), size(LOOK.glass.height() * wide()), at)
        val flight = Flight(ghost, start, turn)
        flights += flight
        addView(ghost, LayoutParams(ghost.wide, ghost.tall))
        flight.move(at.x, at.y)
        return flight
    }

    inner class Flight(val ghost: ProductSendGhost, private val start: PointF, private val mine: Int) {
        var over: Boolean? = null
        private var x = start.x
        private var y = start.y

        fun move(x: Float, y: Float) {
            this.x = x
            this.y = y
            ghost.put(x, y)
            arrows.translationX = x - theme.px(ARROW_WIDE / 2f)
            arrows.translationY = y - theme.px(ARROW_ABOVE)
        }

        fun toward(over: Boolean, share: Float) {
            val first = this.over == null
            val changed = over != this.over
            this.over = over
            val shown = if (over) 1f else share * NEAR
            val target = tall * (1f - shown)
            fill.animate().cancel()
            if (changed && ProductMotion.on) fill.animate().translationY(target).setInterpolator(ProductMotion.curve).setDuration(time(if (first) FILL_MS else 220)).start()
            else fill.translationY = target
            if (!changed) return
            fadeTo(ask, if (over) 0f else 1f, WORDS_MS)
            fadeTo(go, if (over) 1f else 0f, WORDS_MS)
            fadeTo(edge, if (over) EDGE else 0f, WORDS_MS)
            fadeTo(arrows, if (over || boxed) 0f else 1f, WORDS_MS)
            fadeTo(back, if (over) 1f else 0f, WORDS_MS)
            if (over) {
                performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                zoom(OVER, OVER_DROP, 420, ProductMotion.spring)
            } else if (!first) zoom(LIFTED, LIFTED_DROP, 320, ProductMotion.curve)
        }

        fun fly(speedX: Float, speedY: Float, held: Float = HELD) {
            val leads = turn == mine
            if (leads) {
                quiet()
                if (over != true) zoom(OVER, OVER_DROP, 420, ProductMotion.curve)
            }
            if (!ProductMotion.on) { drop(); if (leads) finish(); return }
            if (leads) fill.animate().cancel()
            val from = (1f - fill.translationY / tall).coerceIn(0f, 1f)
            val rise = { gone: Float -> if (turn == mine) fill.translationY = tall * (1f - ProductSendPath.filled(from, gone)) }
            ghost.travel(PointF(x, y), PointF(speedX, speedY.coerceAtLeast(-theme.px(FASTEST))), held, ::goal, rise, time((ProductSendPath.LAST * 1_000).toLong())) {
                performHapticFeedback(if (android.os.Build.VERSION.SDK_INT >= 30) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.CONTEXT_CLICK)
                if (turn != mine) { ghost.vanish(time(140)) { drop() }; return@travel }
                land.setImageBitmap(ghost.front)
                land.visibility = VISIBLE
                empty()
                drop()
                finish()
            }
        }

        fun fall(x: Float, y: Float, done: () -> Unit) {
            val leads = turn == mine
            if (leads) {
                quiet()
                empty()
                shade(0f, BACK_MS, 0)
                zoom(1f, 0f, 360, ProductMotion.curve)
                stage?.let { dim.light(it.level, time(BACK_MS)) }
            }
            if (!ProductMotion.on) { drop(); done(); if (leads) close(); return }
            ghost.fall(x, y, time(BACK_MS)) { drop(); done() }
            if (leads) after(360) { close() }
        }

        fun sharpen(picture: Bitmap) { ghost.sharpen(picture) }

        fun drop() {
            ghost.stop()
            removeView(ghost)
            flights -= this
        }
    }

    private fun goal(): PointF {
        val scale = limited(OVER)
        val place = LOOK.glass
        return PointF(seat.translationX + theme.px(LOOK.width / 2f),
            seat.translationY + theme.px(PIVOT + limitedDrop(OVER_DROP) + (place.centerY() - PIVOT) * scale))
    }

    private fun finish() {
        val picture = (land.drawable as? android.graphics.drawable.BitmapDrawable)?.bitmap?.takeIf { land.visibility == VISIBLE }
        shade(0f, 460, 0)
        zoom(1f, 0f, RETURN_MS, ProductMotion.settle)
        if (picture == null) {
            land.visibility = GONE
            stage?.let { dim.light(it.level, time(380)) }
        }
        if (stage == null) fadeTo(desk, 0f, 460)
        after(if (ProductMotion.on) RETURN_MS else 0) {
            stage?.land(picture, time(LANDED_MS), time(420))
            close()
        }
    }

    private fun close() {
        main.removeCallbacksAndMessages(null)
        climb.cancel()
        quiet(true)
        for (view in listOf(dark, veil, desk, lid, fill)) view.animate().cancel()
        lid.scaleX = 1f
        lid.scaleY = 1f
        lid.translationY = 0f
        dark.alpha = 0f
        veil.alpha = 0f
        land.visibility = GONE
        land.setImageDrawable(null)
        letGo()
        if (!open) return
        bars.free(this)
        viewTreeObserver.removeOnPreDrawListener(follow)
        decor.removeView(this)
        closed()
    }

    private fun letGo() {
        stage?.alpha = 1f
        stage?.free()
        stage = null
    }

    fun floor(on: ProductMacStage?): Float {
        val top = on?.let(::where)?.y ?: 0f
        return top + theme.px(PIVOT + limitedDrop(OVER_DROP) + (LOOK.height - PIVOT) * limited(OVER) + BELOW)
    }

    private fun quiet(now: Boolean = false) {
        climb.cancel()
        for (view in listOf(ask, go, edge, arrows, back)) if (now) { view.animate().cancel(); view.alpha = 0f } else fadeTo(view, 0f, WORDS_MS)
    }

    private fun empty() {
        fadeTo(veil, 0f, FILL_MS)
        fill.animate().translationY(tall).setInterpolator(ProductMotion.curve).setDuration(time(FILL_MS)).start()
    }

    private fun shade(to: Float, ms: Long, wait: Long) {
        if (!ProductMotion.on) { dark.animate().cancel(); dark.alpha = to; return }
        dark.animate().alpha(to).setStartDelay(time(wait)).setDuration(time(ms)).start()
    }

    private fun fadeTo(view: View, to: Float, ms: Long) {
        if (!ProductMotion.on) { view.animate().cancel(); view.alpha = to; return }
        view.animate().alpha(to).setDuration(time(ms)).start()
    }

    private fun zoom(scale: Float, drop: Float, ms: Long, curve: PathInterpolator) {
        if (!ProductMotion.on) return
        val to = limited(scale)
        lid.animate().scaleX(to).scaleY(to).translationY(theme.px(limitedDrop(drop))).setInterpolator(curve).setDuration(time(ms)).start()
    }

    private fun wide(): Float {
        val room = decor.width / resources.displayMetrics.density
        return minOf(OVER, ((room - SIDES) / LID)).coerceAtLeast(1f)
    }

    private fun share() = (wide() - 1f) / (OVER - 1f)

    private fun limited(scale: Float) = 1f + (scale - 1f) * share()

    private fun limitedDrop(drop: Float) = drop * share()

    private fun time(ms: Long) = if (ProductMotion.on) (ms / pace).toLong() else 0L

    private fun after(ms: Long, run: () -> Unit) {
        val mine = turn
        val step = Runnable { if (turn == mine) run() }
        if (ProductMotion.on) main.postDelayed(step, time(ms)) else step.run()
    }

    fun where(view: View): PointF {
        val spot = IntArray(2)
        view.getLocationInWindow(spot)
        return PointF(spot[0].toFloat(), spot[1].toFloat())
    }

    private fun size(value: Float) = theme.px(value).roundToInt()

    private fun say(size: Float) = ui.text("", size, MacPalette.ON_VEIL, strong = true).apply {
        gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
        maxLines = 2
        setAutoSizeTextTypeUniformWithConfiguration(LEAST, size.toInt(), 1, android.util.TypedValue.COMPLEX_UNIT_SP)
    }

    private fun glow(at: Float) = if (at < PEAK) DIM + (1f - DIM) * at / PEAK else 1f - (1f - DIM) * (at - PEAK) / (1f - PEAK)

    companion object {
        const val HELD = 1.15f
        const val MOST = 3
        private val LOOK = ProductMacPicture.Look.STAGE
        private const val LIFTED = 1.2f
        private const val LIFTED_DROP = 22f
        private const val OVER = 1.56f
        private const val OVER_DROP = 70f
        private const val APPEAR = 1.4f
        private const val PIVOT = 81f
        private const val BELOW = 32f
        private const val LID = 234f
        private const val SIDES = 24f
        private const val TOP = 56f
        private const val DARK = .76f
        private const val VEIL = .62f
        private const val EDGE = .45f
        private const val NEAR = .82f
        private const val STILL = .7f
        private const val DIM = .15f
        private const val PEAK = .45f
        private const val ARROWS = 3
        private const val ARROW_WIDE = 26f
        private const val ARROW_ABOVE = 112f
        private const val CLIMB_MS = 1_100L
        private const val CLIMB_STEP = .1636f
        private const val LIGHT_MS = 200L
        private const val WAIT_MS = 120L
        private const val WORDS_MS = 160L
        private const val FILL_MS = 160L
        private const val GATHER_MS = 200L
        private const val BACK_MS = 240L
        private const val NIGHT_MS = 260L
        private const val PEEK_MS = 120L
        private const val RETURN_MS = 560L
        private const val LANDED_MS = 940L
        private const val FASTEST = 2_600f
        private const val LEAST = 8
    }
}

internal class ProductSendGhost(
    context: Context,
    ui: ProductBasicParts,
    private val cards: List<ProductSendCard>,
    count: Int,
    val wide: Int,
    val tall: Int,
    private val start: ProductSendSpot,
) : FrameLayout(context) {
    private val theme = ui.theme
    private val paints = cards.map { paint(it.picture) }.toMutableList()
    private val froms = cards.map { card -> card.from?.let { PointF(it.x - start.x, it.y - start.y) } ?: PointF() }
    private val matrix = Matrix()
    private var near = if (ProductMotion.on) 0f else 1f
    private var full = 0f
    private var held = 1f
    private var wideNow = start.wide
    private var tallNow = start.tall
    private val runs = ArrayList<ValueAnimator>()
    private val number = if (count < 2) null else ui.text(count.toString(), ProductType.CAPTION, theme.onStrong, strong = true).apply {
        gravity = Gravity.CENTER
        minWidth = theme.dp(24)
        minHeight = theme.dp(24)
        setPadding(theme.dp(6), 0, theme.dp(6), 0)
        background = theme.rounded(theme.strong, 12)
    }
    val front: Bitmap? get() = cards.firstOrNull()?.picture

    init {
        setWillNotDraw(false)
        clipChildren = false
        number?.let { addView(it, LayoutParams(-2, theme.dp(24), Gravity.CENTER)) }
        lay()
    }

    fun put(x: Float, y: Float) {
        translationX = x - wide / 2f
        translationY = y - tall / 2f
    }

    fun gather(ms: Long) = run(ms, ProductMotion.curve) { near = it }

    fun grow(to: Float, ms: Long) = run(ms, ProductMotion.curve) { held = 1f + (to - 1f) * it }

    fun sharpen(picture: Bitmap) {
        val card = cards.firstOrNull() ?: return
        card.picture = picture
        paints[0] = paint(picture)
        invalidate()
    }

    fun travel(at: PointF, speed: PointF, top: Float, goal: () -> PointF, rise: (Float) -> Unit, ms: Long, done: () -> Unit) {
        animate().cancel()
        stop()
        val path = goal().let { ProductSendPath(at.x - it.x, at.y - it.y, speed.x, speed.y) }
        val spread = near
        val from = held
        val run = ValueAnimator.ofFloat(0f, ProductSendPath.LAST)
        run.duration = ms
        run.interpolator = null
        run.addUpdateListener {
            val time = it.animatedValue as Float
            val gone = path.gone(time)
            val end = goal()
            near = spread + (1f - spread) * ProductSendPath.smooth(0f, GATHERED, time)
            held = from + (top - from) * ProductSendPath.smooth(0f, RISEN, time)
            full = ProductSendPath.smooth(GROWS, GROWN, gone)
            number?.alpha = 1f - ProductSendPath.smooth(.2f, .55f, gone)
            put(end.x + path.x(time), end.y + path.y(time))
            rise(gone)
            lay()
            if (gone > ProductSendPath.THERE) run.finish()
        }
        finish(run, done)
    }

    fun fall(x: Float, y: Float, ms: Long, done: () -> Unit) {
        animate().cancel()
        stop()
        val from = held
        val spread = near
        animate().translationX(x - wide / 2f).translationY(y - tall / 2f).setInterpolator(ProductMotion.curve).setDuration(ms).start()
        run(ms, ProductMotion.curve, done) {
            held = from + (1f - from) * it
            near = spread * (1f - it)
        }
    }

    fun vanish(ms: Long, done: () -> Unit) { animate().cancel(); animate().alpha(0f).setDuration(ms).withEndAction(done).start() }

    fun stop() {
        val old = runs.toList()
        runs.clear()
        old.forEach { it.cancel() }
    }

    private fun run(ms: Long, curve: PathInterpolator, done: (() -> Unit)? = null, step: (Float) -> Unit) {
        if (!ProductMotion.on) { step(1f); lay(); done?.invoke(); return }
        val run = ValueAnimator.ofFloat(0f, 1f)
        run.duration = ms
        run.interpolator = curve
        run.addUpdateListener { step(it.animatedValue as Float); lay() }
        finish(run, done)
    }

    private fun finish(run: ValueAnimator, done: (() -> Unit)?) {
        run.addListener(object : AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: Animator) { if (runs.remove(run)) done?.invoke() }
        })
        runs += run
        run.start()
    }

    private fun lay() {
        wideNow = start.wide * held + (wide - start.wide * held) * full
        tallNow = start.tall * held + (tall - start.tall * held) * full
        number?.translationX = wideNow / 2f - theme.px(NUMBER_IN)
        number?.translationY = theme.px(NUMBER_IN) - tallNow / 2f
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val round = theme.px(CORNER + (GLASS_CORNER - CORNER) * full)
        for (place in cards.indices.reversed()) {
            val stacked = near * (1f - full)
            val shift = theme.px(STACK) * place * stacked
            canvas.save()
            canvas.translate(width / 2f + froms[place].x * (1f - near) + shift, height / 2f + froms[place].y * (1f - near) - shift)
            canvas.rotate(TILT * place * stacked)
            val paint = paints[place]
            cards[place].picture?.let { picture ->
                val scale = maxOf(wideNow / picture.width, tallNow / picture.height)
                matrix.setScale(scale, scale)
                matrix.postTranslate(-picture.width * scale / 2f, -picture.height * scale / 2f)
                paint.shader?.setLocalMatrix(matrix)
            }
            canvas.drawRoundRect(-wideNow / 2f, -tallNow / 2f, wideNow / 2f, tallNow / 2f, round, round, paint)
            canvas.restore()
        }
    }

    private fun paint(picture: Bitmap?) = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply {
        if (picture == null) color = theme.tile else shader = BitmapShader(picture, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
    }

    private companion object {
        const val STACK = 5f
        const val TILT = 3f
        const val CORNER = 5f
        const val GLASS_CORNER = 11f
        const val NUMBER_IN = 3f
        const val GATHERED = .24f
        const val RISEN = .16f
        const val GROWS = .12f
        const val GROWN = .985f
    }
}
