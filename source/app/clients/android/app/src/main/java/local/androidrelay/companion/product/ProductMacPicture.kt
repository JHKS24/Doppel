package local.androidrelay.companion.product

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.view.View
import android.widget.FrameLayout
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.pow

internal enum class MacKind {
    LAPTOP, DISPLAY, MINI;

    companion object {
        private val boxes = listOf("mini", "studio", "mac pro")

        fun of(battery: MacBatteryState?, known: MacKind?, name: String): MacKind {
            val lower = name.lowercase()
            val alone = "imac" in lower
            return when {
                battery?.percent != null -> LAPTOP
                battery != null -> if (alone) DISPLAY else MINI
                known != null -> known
                alone -> DISPLAY
                boxes.any { it in lower } -> MINI
                else -> LAPTOP
            }
        }
    }
}

internal object MacPalette {
    const val BEZEL = 0xFF08090A.toInt()
    const val EDGE_LIGHT = 0xFF2A2C30.toInt()
    const val EDGE_DARK = 0xFF45484F.toInt()
    const val METAL_LIGHT = 0xFFDADCE1.toInt()
    const val METAL_LIGHT_END = 0xFFA3A7AF.toInt()
    const val METAL_DARK = 0xFFC3C6CC.toInt()
    const val METAL_DARK_END = 0xFF7A7E86.toInt()
    const val CUT_LIGHT = 0xFF8A8E96.toInt()
    const val CUT_DARK = 0xFF5F636B.toInt()
    const val BAR = 0x38000000
    const val DOCK = 0x47FFFFFF
    const val CLEAR = 0x00000000
    const val DEEP = 0x2E000000
    const val ASLEEP = 0xFF050506.toInt()
    const val ASLEEP_WORDS = 0xFFC9CBD0.toInt()
    const val BUTTON = 0xFFF2F2F3.toInt()
    const val BUTTON_WORDS = 0xFF131416.toInt()
    const val VEIL = 0x9E0A0C12.toInt()
    const val SHADE = 0xB8000000.toInt()
    const val LID_FACE = 0xFF0B0C0E.toInt()
    const val LID_LINE = 0x8C969BA5.toInt()
    const val LID_OFF = 0xFF050608.toInt()
    const val LID_RIM = 0xFFA6AAB2.toInt()
    const val LID_BACK = 0xFF8D9098.toInt()
    const val LID_EDGE = 0x80FFFFFF.toInt()
    val LID_TOP = intArrayOf(0xFFDDE0E5.toInt(), 0xFFC3C7CE.toInt(), 0xFFB1B5BD.toInt())
    val LIP = intArrayOf(0xFFB8BBC0.toInt(), 0xFFF8FCFF.toInt(), 0xFFF8FCFF.toInt(), 0xFFAAACB2.toInt())
    val LID_SHEEN = intArrayOf(0x2EFFFFFF, 0x00FFFFFF, 0x29141822)
    const val DECK_FAR = 0xFF7E828B.toInt()
    const val DECK_NEAR = 0xFFB9BCC4.toInt()
    const val KEYBOARD = 0xFF1B1C1F.toInt()
    const val KEY = 0xFF2B2D31.toInt()
    const val PAD = 0xFF9EA2AA.toInt()
    const val SEAM = 0xFF101114.toInt()
    const val SCOOP = 0xFF6E727A.toInt()
    const val CORD_SHADOW = 0x66000000
    const val CORD = 0xFF7A7E87.toInt()
    const val CORD_LIGHT = 0xFFB9BDC5.toInt()
    const val CORD_SHINE = 0x8CFFFFFF.toInt()
    const val PLUG = 0xFFA4A8B0.toInt()
    const val PLUG_TOP = 0xFFD9DCE1.toInt()
    const val ON_VEIL = 0xFFFFFFFF.toInt()
    const val BLACK = 0xFF000000.toInt()
    val SKY = intArrayOf(0xFF5E86A8.toInt(), 0xFFB9CBD3.toInt(), 0xFFEBD9BE.toInt())
    val SKY_STOPS = floatArrayOf(0f, .5f, .74f)
    const val SUN = 0xFFFBF1DC.toInt()
    val HILLS = listOf(
        0xFF8FA6B2.toInt() to "M0 98 L26 84 L44 92 L78 66 L104 88 L128 78 L158 96 L190 80 L234 100 V150 H0Z",
        0xFF5F7E8E.toInt() to "M0 112 L34 98 L60 108 L96 88 L132 110 L170 98 L206 112 L234 104 V150 H0Z",
        0xFF35525F.toInt() to "M0 124 C40 108 70 122 104 116 S176 106 234 122 V150 H0Z",
        0xFF1D323C.toInt() to "M0 138 C50 124 90 138 134 130 S206 128 234 136 V150 H0Z",
    )
    const val SCENE_WIDTH = 234f
    const val SCENE_HEIGHT = 150f
}

private object MacScene {
    private val sky = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = LinearGradient(0f, 0f, 0f, MacPalette.SCENE_HEIGHT, MacPalette.SKY, MacPalette.SKY_STOPS, Shader.TileMode.CLAMP)
    }
    private val sun = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = MacPalette.SUN }
    private val hills = MacPalette.HILLS.map { (color, path) ->
        Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color } to SvgPath.parse(path)
    }

    fun draw(canvas: Canvas, area: RectF) {
        val scale = maxOf(area.width() / MacPalette.SCENE_WIDTH, area.height() / MacPalette.SCENE_HEIGHT)
        canvas.save()
        canvas.translate(area.centerX() - MacPalette.SCENE_WIDTH * scale / 2f, area.centerY() - MacPalette.SCENE_HEIGHT * scale / 2f)
        canvas.scale(scale, scale)
        canvas.drawRect(0f, 0f, MacPalette.SCENE_WIDTH, MacPalette.SCENE_HEIGHT, sky)
        canvas.drawCircle(168f, 72f, 9f, sun)
        hills.forEach { (paint, path) -> canvas.drawPath(path, paint) }
        canvas.restore()
    }
}

internal object ProductMacLight {
    fun shade(level: Float): Float = .95f * (1f - level.coerceIn(0f, 1f)).pow(.85f)

    fun rim(level: Float): Float = .26f * (1f - level / .5f).coerceIn(0f, 1f)
}

internal class ProductMacShade(context: Context, theme: ProductTheme) : FrameLayout(context) {
    private val dark = View(context).apply { setBackgroundColor(MacPalette.BLACK) }
    private val line = View(context).apply { background = theme.rounded(MacPalette.CLEAR, 7, MacPalette.ON_VEIL) }
    var level = 1f
        private set

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        listOf(dark, line).forEach { addView(it, LayoutParams(-1, -1)) }
        put(0)
    }

    fun light(next: Float, ms: Long) {
        if (next == level && ms > 0) return
        level = next
        put(if (ProductMotion.on && isAttachedToWindow) ms else 0)
    }

    private fun put(ms: Long) = listOf(dark to ProductMacLight.shade(level), line to ProductMacLight.rim(level)).forEach { (view, alpha) ->
        view.animate().cancel()
        if (ms <= 0) view.alpha = alpha else view.animate().alpha(alpha).setInterpolator(ProductMotion.curve).setDuration(ms).start()
    }
}

internal class ProductMacPicture(context: Context, private val theme: ProductTheme, private val look: Look, private val scale: Float = 1f) : View(context) {
    enum class Look(val width: Float, val height: Float, val glass: RectF) {
        STAGE(286f, 178f, RectF(30f, 5f, 256f, 148f)), CARD(112f, 72f, RectF(14f, 9f, 98f, 63f))
    }

    fun over(density: Float) = Rect(floor(look.glass.left * density).toInt(), floor(look.glass.top * density).toInt(), ceil(look.glass.right * density).toInt(), ceil(look.glass.bottom * density).toInt())

    var kind = MacKind.LAPTOP
        set(value) {
            if (field == value) return
            field = value
            if (value != MacKind.LAPTOP) run.jump(0f) else invalidate()
        }
    var lit = 1f
        set(value) { if (field != value) { field = value; if (shut > 0f) invalidate() } }
    var rim = 0f
        set(value) { if (field != value) { field = value; if (shut > 0f) invalidate() } }
    var tint = 0
        set(value) { if (field != value) { field = value; if (shut > 0f) invalidate() } }
    var turned: (Float) -> Unit = {}
    val shut: Float get() = spring.at
    var paper: Bitmap? = null
        private set
    private var before: Bitmap? = null
    private var worn = 1f
    private var change: ValueAnimator? = null
    private val spring = ProductSpring(FOLD)
    private val run = ProductSpringRun(this, spring) {
        setLayerType(if (spring.still) LAYER_TYPE_HARDWARE else LAYER_TYPE_NONE, null)
        invalidate()
        turned(shut)
    }
    private val lid by lazy { ProductMacLid() }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val print = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val cut = Rect()
    private val area = RectF()
    private val inside = Path()

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        setLayerType(LAYER_TYPE_HARDWARE, null)
    }

    fun fold(shut: Boolean, pull: Float = FOLD, smooth: Boolean = true) =
        run.to(if (shut && kind == MacKind.LAPTOP) 1f else 0f, pull, smooth)

    fun jump(shut: Float) = run.jump(if (kind == MacKind.LAPTOP) shut else 0f)

    fun wear(next: Bitmap?, smooth: Boolean = true) {
        if (next === paper) return
        change?.cancel()
        before = paper
        paper = next
        worn = 1f
        invalidate()
        if (!smooth || !ProductMotion.on || !isAttachedToWindow || !isShown) { before = null; return }
        worn = 0f
        change = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = ProductMotion.LONG_MS
            addUpdateListener { worn = it.animatedValue as Float; if (worn == 1f) before = null; invalidate() }
            start()
        }
    }

    override fun onDetachedFromWindow() {
        change?.end()
        run.jump(spring.goal)
        super.onDetachedFromWindow()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) =
        setMeasuredDimension(Math.round(theme.px(look.width * scale)), Math.round(theme.px(look.height * scale)))

    override fun onDraw(canvas: Canvas) {
        canvas.save()
        canvas.scale(width / look.width, height / look.height)
        if (look == Look.STAGE) stage(canvas) else card(canvas)
        canvas.restore()
    }

    private fun stage(canvas: Canvas) {
        if (kind == MacKind.LAPTOP) {
            val open = shut == 0f
            lid.draw(canvas, shut, spring.still, if (open) 1f else lit, if (open) 0 else tint, if (open) 0f else rim, ::skin)
            return
        }
        frame(canvas, 25f, 0f, 236f, 153f, 12f, 1f)
        area.set(look.glass)
        glass(canvas, ProductMacLid.CORNER, true)
        metal(153f, 165f)
        canvas.drawRect(126f, 153f, 160f, 165f, paint)
        metal(165f, 169f)
        round(canvas, 104f, 165f, 182f, 169f, 2f)
        if (kind == MacKind.MINI) {
            metal(154f, 169f)
            round(canvas, 206f, 154f, 260f, 169f, 5f)
        }
    }

    private fun card(canvas: Canvas) {
        when (kind) {
            MacKind.LAPTOP -> {
                screen(canvas, 11f, 6f, 90f, 60f)
                metal(66f, 72f)
                bottom(canvas, 0f, 66f, 112f, 72f, 1f, 6f)
            }
            MacKind.DISPLAY -> {
                screen(canvas, 11f, 4f, 90f, 58f)
                metal(62f, 69f)
                canvas.drawRect(49f, 62f, 63f, 69f, paint)
                metal(69f, 72f)
                round(canvas, 40f, 69f, 72f, 72f, 1f)
            }
            MacKind.MINI -> {
                metal(41f, 69f)
                round(canvas, 21f, 41f, 91f, 69f, 8f)
                paint.shader = LinearGradient(0f, 59f, 0f, 69f, MacPalette.CLEAR, MacPalette.DEEP, Shader.TileMode.CLAMP)
                round(canvas, 21f, 41f, 91f, 69f, 8f)
                paint.shader = null
            }
        }
    }

    private fun screen(canvas: Canvas, left: Float, top: Float, width: Float, height: Float) {
        frame(canvas, left, top, width, height, 6f, 0f)
        area.set(left + 3f, top + 3f, left + width - 3f, top + height - 3f)
        glass(canvas, 3f, false)
    }

    private fun frame(canvas: Canvas, left: Float, top: Float, width: Float, height: Float, corner: Float, down: Float) {
        fill(if (theme.dark) MacPalette.EDGE_DARK else MacPalette.EDGE_LIGHT)
        round(canvas, left - 1f, top + down - 1f, left + width + 1f, top + height, corner + 1f)
        fill(MacPalette.BEZEL)
        round(canvas, left, top + down, left + width, top + height, corner)
    }

    private fun glass(canvas: Canvas, corner: Float, big: Boolean) {
        inside.rewind()
        inside.addRoundRect(area, corner, corner, Path.Direction.CW)
        canvas.save()
        canvas.clipPath(inside)
        if (big) skin(canvas, area) else MacScene.draw(canvas, area)
        canvas.restore()
    }

    private fun skin(canvas: Canvas, area: RectF) {
        if (worn < 1f) {
            sheet(canvas, area, before)
            canvas.saveLayerAlpha(area, (worn * 255f).toInt())
            sheet(canvas, area, paper)
            canvas.restore()
        } else sheet(canvas, area, paper)
        if (kind != MacKind.LAPTOP) return
        fill(MacPalette.BEZEL)
        bottom(canvas, area.centerX() - 13f, area.top - 1f, area.centerX() + 13f, area.top + 6f, 0f, 4f)
    }

    private fun sheet(canvas: Canvas, area: RectF, paper: Bitmap?) {
        if (paper != null) {
            val by = minOf(paper.width / area.width(), paper.height / area.height())
            val wide = (area.width() * by / 2f).toInt().coerceAtLeast(1)
            val tall = (area.height() * by / 2f).toInt().coerceAtLeast(1)
            cut.set(paper.width / 2 - wide, paper.height / 2 - tall, paper.width / 2 + wide, paper.height / 2 + tall)
            canvas.drawBitmap(paper, cut, area, print)
            return
        }
        MacScene.draw(canvas, area)
        fill(MacPalette.BAR)
        canvas.drawRect(area.left, area.top, area.right, area.top + 7f, paint)
        fill(MacPalette.DOCK)
        canvas.drawRoundRect(area.centerX() - 55f, area.bottom - 16f, area.centerX() + 55f, area.bottom - 5f, 4f, 4f, paint)
    }

    private fun fill(color: Int) {
        paint.shader = null
        paint.color = color
    }

    private fun metal(top: Float, bottom: Float) {
        paint.color = MacPalette.BLACK
        paint.shader = LinearGradient(0f, top, 0f, bottom, if (theme.dark) MacPalette.METAL_DARK else MacPalette.METAL_LIGHT,
            if (theme.dark) MacPalette.METAL_DARK_END else MacPalette.METAL_LIGHT_END, Shader.TileMode.CLAMP)
    }

    private fun round(canvas: Canvas, left: Float, top: Float, right: Float, bottom: Float, corner: Float) =
        canvas.drawRoundRect(left, top, right, bottom, corner, corner, paint)

    private fun bottom(canvas: Canvas, left: Float, top: Float, right: Float, bottom: Float, upper: Float, lower: Float) {
        inside.rewind()
        inside.addRoundRect(left, top, right, bottom, floatArrayOf(upper, upper, upper, upper, lower, lower, lower, lower), Path.Direction.CW)
        canvas.drawPath(inside, paint)
    }

    companion object {
        const val FOLD = 7.8f
        const val LIFT = 24f
    }
}
