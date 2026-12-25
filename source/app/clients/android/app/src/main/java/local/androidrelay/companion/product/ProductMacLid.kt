package local.androidrelay.companion.product

import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

internal class MacEye {
    private var lean = 0f
    private var flat = 1f
    private var grow = 1f
    private var drop = 0f
    var turn = 0f
        private set
    var x = 0f
        private set
    var y = 0f
        private set

    init { look(0f) }

    fun look(shut: Float) {
        turn = LEAN * shut * shut * (3f - 2f * shut) * MacBody.RAD
        lean = sin(turn)
        flat = cos(turn)
        grow = 1f + (SMALL - 1f) * shut
        drop = FLOOR + (FLOOR_SHUT - FLOOR) * shut - MacBody.DEEP * lean * FAR / (FAR - MacBody.DEEP * flat) * grow
    }

    fun put(across: Float, up: Float, near: Float) {
        val size = FAR / (FAR - (up * lean + near * flat)) * grow
        x = MIDDLE + across * size
        y = drop - (up * flat - near * lean) * size
    }

    fun sees(up: Float, near: Float) = up * lean + near * flat

    fun floor(shut: Float) = FLOOR + (FLOOR_SHUT - FLOOR) * shut

    companion object {
        const val MIDDLE = 143f
        const val FLOOR = 163.8f
        private const val FLOOR_SHUT = 144.8f
        private const val FAR = 848f
        private const val LEAN = 24f
        private const val SMALL = .92f
    }
}

internal object MacBody {
    const val WIDE = 234f
    const val DEEP = 154f
    const val HIGH = 8.6f
    const val THICK = 3.7f
    const val ROUND = 11f
    const val RAD = (Math.PI / 180.0).toFloat()
    private const val SIDE = -.12f
    private const val ABOVE = .82f
    private const val FRONT = .74f

    fun ring(inset: Float, step: Int): FloatArray {
        val half = WIDE / 2f - inset
        val round = maxOf(.5f, ROUND - inset * .6f)
        val out = ArrayList<Float>()
        listOf(Triple(half - round, DEEP - inset - round, 0), Triple(round - half, DEEP - inset - round, 90),
            Triple(round - half, inset + round, 180), Triple(half - round, inset + round, 270)).forEach { (x, z, from) ->
            for (at in 0..90 step step) {
                val turn = (from + at) * RAD
                out += x + round * cos(turn)
                out += z + round * sin(turn)
            }
        }
        return out.toFloatArray()
    }

    fun light(x: Float, y: Float, z: Float) = maxOf(0f, y * ABOVE + z * FRONT + x * SIDE)

    fun metal(light: Float, by: Float): Int {
        val value = min(1f, .34f + light * .6f) * by
        fun part(most: Int) = (most * value).toInt().coerceIn(0, 255)
        return MacPalette.BLACK or (part(222) shl 16) or (part(225) shl 8) or part(232)
    }
}

internal class MacCase(cut: Int, bend: Int) {
    private val levels = (0..90 step bend).map { MacBody.ring(7.5f * (1f - sin(it * MacBody.RAD)), cut) to 6.4f * (1f - cos(it * MacBody.RAD)) } +
        listOf(MacBody.ring(0f, cut) to MacBody.HIGH - .45f, MacBody.ring(.45f, cut) to MacBody.HIGH)
    val around = levels[0].first.size / 2
    private val bands = levels.size - 1
    private val spots = FloatArray(levels.size * around * 2)
    private val colors = IntArray(bands * around)
    private val ups = FloatArray(bands * around)
    private val nears = FloatArray(bands * around)
    private val front = BooleanArray(bands * around)

    init {
        repeat(bands) { band ->
            val (low, lowUp) = levels[band]
            val (high, highUp) = levels[band + 1]
            repeat(around) { at ->
                val next = (at + 1) % around
                val along = floatArrayOf(low[next * 2] - low[at * 2], 0f, low[next * 2 + 1] - low[at * 2 + 1])
                val rise = floatArrayOf(high[at * 2] - low[at * 2], highUp - lowUp, high[at * 2 + 1] - low[at * 2 + 1])
                var x = along[1] * rise[2] - along[2] * rise[1]
                var y = along[2] * rise[0] - along[0] * rise[2]
                var z = along[0] * rise[1] - along[1] * rise[0]
                val long = sqrt(x * x + y * y + z * z).takeIf { it > 0f } ?: 1f
                x /= long; y /= long; z /= long
                val inward = x * low[at * 2] + z * (low[at * 2 + 1] - MacBody.DEEP / 2f) < 0f
                if (if (abs(y) < .2f) inward else (y > 0f) != (band == bands - 1)) { x = -x; y = -y; z = -z }
                val spot = band * around + at
                colors[spot] = MacBody.metal(MacBody.light(x, y, z), if (band == bands - 1) 1.12f else .95f)
                ups[spot] = y
                nears[spot] = z
                front[spot] = min(low[at * 2 + 1], low[next * 2 + 1]) >= MacBody.DEEP - MacBody.ROUND - 1.5f
            }
        }
    }

    fun look(eye: MacEye) = levels.forEachIndexed { level, (ring, up) ->
        repeat(around) { at ->
            eye.put(ring[at * 2], up, ring[at * 2 + 1])
            spots[(level * around + at) * 2] = eye.x
            spots[(level * around + at) * 2 + 1] = eye.y
        }
    }

    fun draw(eye: MacEye, near: Boolean, put: (FloatArray, Int, Int, Int, Int, Int) -> Unit) {
        for (spot in colors.indices) {
            if (front[spot] != near || eye.sees(ups[spot], nears[spot]) <= .02f) continue
            val band = spot / around
            if (near && band == bands - 1) continue
            val at = spot % around
            val next = (at + 1) % around
            val low = band * around
            put(spots, low + at, low + next, low + around + next, low + around + at, colors[spot])
        }
    }

    fun lip(path: Path) {
        val last = around / 2
        path.rewind()
        for (at in 0 until last) {
            val spot = ((bands - 1) * around + at) * 2
            if (at == 0) path.moveTo(spots[spot], spots[spot + 1]) else path.lineTo(spots[spot], spots[spot + 1])
        }
        for (at in last - 1 downTo 0) {
            val spot = (bands * around + at) * 2
            path.lineTo(spots[spot], spots[spot + 1])
        }
        path.close()
    }

    fun top(path: Path) = trace(path, spots, (levels.size - 1) * around, around)

    companion object {
        fun trace(path: Path, spots: FloatArray, from: Int, count: Int) {
            path.rewind()
            repeat(count) { at ->
                val x = spots[(from + at) * 2]
                val y = spots[(from + at) * 2 + 1]
                if (at == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            path.close()
        }
    }
}

internal class ProductMacLid {
    private class Grain(cut: Int, bend: Int) {
        val case = MacCase(cut, bend)
        val outer = MacBody.ring(0f, cut)
        val soft = MacBody.ring(1f, cut)
        val seam = MacBody.ring(1.6f, cut)
        val inn = FloatArray(outer.size)
        val mid = FloatArray(outer.size)
        val out = FloatArray(outer.size)
        val low = FloatArray(outer.size)
    }

    private val fine by lazy { Grain(6, 5) }
    private val quick by lazy { Grain(18, 15) }
    private val eye = MacEye()
    private val facet = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL_AND_STROKE; strokeWidth = .5f }
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE }
    private val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = RadialGradient(0f, 0f, SHADOW, MacPalette.BLACK, MacPalette.CLEAR, Shader.TileMode.CLAMP)
    }
    private val path = Path()
    private val glass = Path()
    private val flat = Matrix()
    private val from = floatArrayOf(0f, 0f, AREA.width(), 0f, AREA.width(), AREA.height(), 0f, AREA.height())
    private val to = FloatArray(8)

    fun draw(canvas: Canvas, shut: Float, still: Boolean, lit: Float, tint: Int, rim: Float, screen: (Canvas, RectF) -> Unit) {
        val grain = if (still) fine else quick
        val tilt = 90f * (1f - shut) * MacBody.RAD
        eye.look(shut)
        grain.case.look(eye)
        if (shut > 0f) shade(canvas, shut)
        val back = sin(eye.turn - tilt) > 0f
        val put = { spots: FloatArray, a: Int, b: Int, c: Int, d: Int, color: Int -> facet(canvas, spots, a, b, c, d, color) }
        grain.case.draw(eye, false, put)
        if (back) front(canvas, grain.case, put)
        if (eye.turn > .02f) deck(canvas, grain.case)
        fold(grain.outer, 0f, tilt, grain.inn)
        fold(grain.outer, MacBody.THICK - 1f, tilt, grain.mid)
        fold(grain.soft, MacBody.THICK, tilt, grain.out)
        if (shut > .9f) {
            grain.seam.indices.step(2).forEach { eye.put(grain.seam[it], MacBody.HIGH + .3f, grain.seam[it + 1]); grain.low[it] = eye.x; grain.low[it + 1] = eye.y }
            solid(canvas, grain.low, MacPalette.SEAM, (shut - .9f) * 10f)
        }
        if (back) {
            face(canvas, grain, tilt, shut, lit, tint, rim, screen)
            solid(canvas, grain.mid, MacPalette.LID_RIM)
            side(canvas, grain, grain.inn, grain.mid, tilt, 1f)
            side(canvas, grain, grain.mid, grain.out, tilt, 1.16f)
            cover(canvas, grain, tilt)
        } else {
            solid(canvas, grain.out, MacPalette.LID_BACK)
            side(canvas, grain, grain.mid, grain.out, tilt, 1f)
            side(canvas, grain, grain.inn, grain.mid, tilt, 1f)
            face(canvas, grain, tilt, shut, lit, tint, rim, screen)
            hinge(canvas, tilt)
            front(canvas, grain.case, put)
        }
        scoop(canvas)
    }

    private fun front(canvas: Canvas, case: MacCase, put: (FloatArray, Int, Int, Int, Int, Int) -> Unit) {
        case.draw(eye, true, put)
        eye.put(-MacBody.WIDE / 2f, MacBody.HIGH, MacBody.DEEP - MacBody.ROUND)
        val left = eye.x
        val right = 2f * MacEye.MIDDLE - left
        val bend = MacBody.ROUND / (right - left)
        case.lip(path)
        fill.color = MacPalette.BLACK
        fill.shader = LinearGradient(left, 0f, right, 0f, MacPalette.LIP, floatArrayOf(0f, bend, 1f - bend, 1f), Shader.TileMode.CLAMP)
        canvas.drawPath(path, fill)
        fill.shader = null
    }

    private fun shade(canvas: Canvas, shut: Float) {
        canvas.save()
        canvas.translate(MacEye.MIDDLE, eye.floor(shut) + 4f)
        canvas.scale(1f, .07f)
        shadow.alpha = (.55f * shut * 255f).toInt()
        canvas.drawRect(-SHADOW, -SHADOW, SHADOW, SHADOW, shadow)
        canvas.restore()
    }

    private fun facet(canvas: Canvas, spots: FloatArray, a: Int, b: Int, c: Int, d: Int, color: Int) {
        path.rewind()
        path.moveTo(spots[a * 2], spots[a * 2 + 1])
        path.lineTo(spots[b * 2], spots[b * 2 + 1])
        path.lineTo(spots[c * 2], spots[c * 2 + 1])
        path.lineTo(spots[d * 2], spots[d * 2 + 1])
        path.close()
        facet.color = color
        canvas.drawPath(path, facet)
    }

    private fun solid(canvas: Canvas, spots: FloatArray, color: Int, alpha: Float = 1f) {
        MacCase.trace(path, spots, 0, spots.size / 2)
        fill.shader = null
        fill.color = color
        if (alpha < 1f) fill.alpha = (alpha * 255f).toInt()
        canvas.drawPath(path, fill)
    }

    private fun deck(canvas: Canvas, case: MacCase) {
        eye.put(0f, MacBody.HIGH, 0f)
        val far = eye.y
        eye.put(0f, MacBody.HIGH, MacBody.DEEP)
        case.top(path)
        fill.color = MacPalette.BLACK
        fill.shader = LinearGradient(0f, far, 0f, eye.y, MacPalette.DECK_FAR, MacPalette.DECK_NEAR, Shader.TileMode.CLAMP)
        canvas.drawPath(path, fill)
        fill.shader = null
        path.rewind()
        plate(-114f, 114f, 20f, 84f)
        paint(canvas, MacPalette.KEYBOARD)
        path.rewind()
        repeat(5) { row -> repeat(14) { key -> plate(-112f + key * 16.1f, -97.6f + key * 16.1f, 22f + row * 12.4f, 32.8f + row * 12.4f) } }
        paint(canvas, MacPalette.KEY)
        path.rewind()
        plate(-44f, 44f, 94f, 146f)
        paint(canvas, MacPalette.PAD)
    }

    private fun plate(left: Float, right: Float, far: Float, near: Float) {
        val by = MacBody.WIDE / 279f
        eye.put(left * by, MacBody.HIGH, far); path.moveTo(eye.x, eye.y)
        eye.put(right * by, MacBody.HIGH, far); path.lineTo(eye.x, eye.y)
        eye.put(right * by, MacBody.HIGH, near); path.lineTo(eye.x, eye.y)
        eye.put(left * by, MacBody.HIGH, near); path.lineTo(eye.x, eye.y)
        path.close()
    }

    private fun paint(canvas: Canvas, color: Int) {
        fill.color = color
        canvas.drawPath(path, fill)
    }

    private fun hang(across: Float, along: Float, out: Float, tilt: Float) =
        eye.put(across, MacBody.HIGH + .8f + along * sin(tilt) + out * cos(tilt), along * cos(tilt) - out * sin(tilt))

    private fun fold(ring: FloatArray, out: Float, tilt: Float, into: FloatArray) {
        for (at in ring.indices step 2) {
            hang(ring[at], ring[at + 1], out, tilt)
            into[at] = eye.x
            into[at + 1] = eye.y
        }
    }

    private fun side(canvas: Canvas, grain: Grain, inner: FloatArray, outer: FloatArray, tilt: Float, by: Float) {
        val ring = grain.outer
        val count = ring.size / 2
        for (at in 0 until count) {
            val next = (at + 1) % count
            val x = ring[next * 2 + 1] - ring[at * 2 + 1]
            val z = ring[at * 2] - ring[next * 2]
            val long = hypot(x, z).takeIf { it > 0f } ?: 1f
            val away = if (x * ring[at * 2] + z * (ring[at * 2 + 1] - MacBody.DEEP / 2f) < 0f) -1f / long else 1f / long
            val up = z * away * sin(tilt)
            val near = z * away * cos(tilt)
            if (eye.sees(up, near) <= .01f) continue
            path.rewind()
            path.moveTo(inner[at * 2], inner[at * 2 + 1])
            path.lineTo(inner[next * 2], inner[next * 2 + 1])
            path.lineTo(outer[next * 2], outer[next * 2 + 1])
            path.lineTo(outer[at * 2], outer[at * 2 + 1])
            path.close()
            facet.color = MacBody.metal(MacBody.light(x * away, up, near), by)
            canvas.drawPath(path, facet)
        }
    }

    private fun face(canvas: Canvas, grain: Grain, tilt: Float, shut: Float, lit: Float, tint: Int, rim: Float, screen: (Canvas, RectF) -> Unit) {
        solid(canvas, grain.inn, MacPalette.LID_FACE)
        line.color = MacPalette.LID_LINE
        line.strokeWidth = .9f
        canvas.drawPath(path, line)
        corner(0, -HALF, TOP, tilt)
        corner(1, HALF, TOP, tilt)
        corner(2, HALF, LOW, tilt)
        corner(3, -HALF, LOW, tilt)
        flat.setPolyToPoly(from, 0, to, 0, 4)
        glass.rewind()
        glass.addRoundRect(AREA, CORNER, CORNER, Path.Direction.CW)
        glass.transform(flat)
        val off = min(1f, shut * 2.4f)
        if (off < 1f) {
            canvas.save()
            canvas.clipPath(glass)
            canvas.concat(flat)
            if (tint != 0) canvas.drawColor(tint) else screen(canvas, AREA)
            canvas.restore()
        }
        val dark = 1f - (1f - off) * lit
        if (dark > 0f) {
            fill.color = MacPalette.LID_OFF
            fill.alpha = (dark * 255f).toInt()
            canvas.drawPath(glass, fill)
        }
        if (rim * (1f - off) > 0f) {
            line.color = MacPalette.ON_VEIL
            line.alpha = (rim * (1f - off) * 255f).toInt()
            line.strokeWidth = 1f
            canvas.drawPath(glass, line)
        }
    }

    private fun corner(at: Int, across: Float, along: Float, tilt: Float) {
        hang(across, along, 0f, tilt)
        to[at * 2] = eye.x
        to[at * 2 + 1] = eye.y
    }

    private fun cover(canvas: Canvas, grain: Grain, tilt: Float) {
        hang(0f, 0f, MacBody.THICK, tilt)
        val far = eye.y
        hang(0f, MacBody.DEEP, MacBody.THICK, tilt)
        val near = eye.y
        MacCase.trace(path, grain.out, 0, grain.out.size / 2)
        fill.color = MacPalette.BLACK
        fill.shader = LinearGradient(8f, far - 20f, 278f, near + 20f, MacPalette.LID_TOP, null, Shader.TileMode.CLAMP)
        canvas.drawPath(path, fill)
        fill.shader = LinearGradient(0f, far, 0f, near, MacPalette.LID_SHEEN, null, Shader.TileMode.CLAMP)
        canvas.drawPath(path, fill)
        fill.shader = null
        canvas.save()
        canvas.clipPath(path)
        line.color = MacPalette.LID_EDGE
        line.strokeWidth = 1.1f
        canvas.drawPath(path, line)
        canvas.restore()
    }

    private fun hinge(canvas: Canvas, tilt: Float) {
        path.rewind()
        eye.put(-92f, MacBody.HIGH, 1.5f); path.moveTo(eye.x, eye.y)
        eye.put(92f, MacBody.HIGH, 1.5f); path.lineTo(eye.x, eye.y)
        hang(92f, 3.2f, 0f, tilt); path.lineTo(eye.x, eye.y)
        hang(-92f, 3.2f, 0f, tilt); path.lineTo(eye.x, eye.y)
        path.close()
        paint(canvas, MacPalette.BEZEL)
    }

    private fun scoop(canvas: Canvas) {
        path.rewind()
        for (at in 0..12) {
            eye.put(-21f + at * 3.5f, MacBody.HIGH, MacBody.DEEP - .2f)
            if (at == 0) path.moveTo(eye.x, eye.y) else path.lineTo(eye.x, eye.y)
        }
        for (at in 12 downTo 0) {
            eye.put(-21f + at * 3.5f, MacBody.HIGH - 1.5f * sin(Math.PI * at / 12).toFloat().coerceAtLeast(0f).pow(.4f), MacBody.DEEP)
            path.lineTo(eye.x, eye.y)
        }
        path.close()
        paint(canvas, MacPalette.SCOOP)
    }

    companion object {
        val AREA = RectF(0f, 0f, 226f, 143f)
        const val CORNER = 7f
        private const val HALF = 113f
        private const val TOP = 149.4f
        private const val LOW = 6.4f
        private const val SHADOW = 150f
    }
}
