package local.androidrelay.companion.product

import android.graphics.Path
import android.graphics.RectF
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.max
import kotlin.math.sqrt

internal object SvgPath {
    private class Scanner(private val data: String) {
        private var at = 0

        private fun skip() {
            while (at < data.length && (data[at] == ',' || data[at].isWhitespace())) at++
        }

        fun more(): Boolean {
            skip()
            return at < data.length
        }

        fun command(): Char? {
            skip()
            return data[at].takeIf(Char::isLetter)?.also { at++ }
        }

        fun number(): Float {
            skip()
            val start = at
            if (data[at] == '-' || data[at] == '+') at++
            var dot = false
            while (at < data.length && (data[at].isDigit() || data[at] == '.' && !dot)) {
                if (data[at] == '.') dot = true
                at++
            }
            return data.substring(start, at).toFloat()
        }

        fun flag(): Boolean {
            skip()
            return data[at++] == '1'
        }
    }

    fun parse(data: String) = Path().also { parseInto(it, data) }

    fun parseInto(path: Path, data: String) {
        val scan = Scanner(data)
        var command = 'M'
        var x = 0f
        var y = 0f
        var startX = 0f
        var startY = 0f
        var controlX = 0f
        var controlY = 0f
        var cubic = false
        while (scan.more()) {
            scan.command()?.let { command = it }
            val relative = command.isLowerCase()
            fun nextX() = scan.number() + if (relative) x else 0f
            fun nextY() = scan.number() + if (relative) y else 0f
            val kind = command.uppercaseChar()
            when (kind) {
                'Z' -> { path.close(); x = startX; y = startY }
                'M' -> {
                    val toX = nextX(); val toY = nextY()
                    path.moveTo(toX, toY)
                    x = toX; y = toY; startX = toX; startY = toY
                    command = if (relative) 'l' else 'L'
                }
                'L' -> { val toX = nextX(); val toY = nextY(); path.lineTo(toX, toY); x = toX; y = toY }
                'H' -> { x = nextX(); path.lineTo(x, y) }
                'V' -> { y = nextY(); path.lineTo(x, y) }
                'C', 'S' -> {
                    val fromX = if (kind == 'C') nextX() else if (cubic) 2 * x - controlX else x
                    val fromY = if (kind == 'C') nextY() else if (cubic) 2 * y - controlY else y
                    controlX = nextX(); controlY = nextY()
                    val toX = nextX(); val toY = nextY()
                    path.cubicTo(fromX, fromY, controlX, controlY, toX, toY)
                    x = toX; y = toY
                }
                'Q' -> {
                    val midX = nextX(); val midY = nextY(); val toX = nextX(); val toY = nextY()
                    path.quadTo(midX, midY, toX, toY)
                    x = toX; y = toY
                }
                'A' -> {
                    val radiusX = scan.number(); val radiusY = scan.number(); scan.number()
                    val large = scan.flag(); val sweep = scan.flag()
                    val toX = nextX(); val toY = nextY()
                    arc(path, x, y, radiusX, radiusY, large, sweep, toX, toY)
                    x = toX; y = toY
                }
                else -> error("SVG_COMMAND $command")
            }
            cubic = kind == 'C' || kind == 'S'
        }
    }

    private fun arc(path: Path, x1: Float, y1: Float, radiusX: Float, radiusY: Float, large: Boolean, sweep: Boolean, x2: Float, y2: Float) {
        var rx = abs(radiusX.toDouble())
        var ry = abs(radiusY.toDouble())
        if (rx == 0.0 || ry == 0.0 || x1 == x2 && y1 == y2) { path.lineTo(x2, y2); return }
        val dx = (x1 - x2) / 2.0
        val dy = (y1 - y2) / 2.0
        val lambda = dx * dx / (rx * rx) + dy * dy / (ry * ry)
        if (lambda > 1.0) { val scale = sqrt(lambda); rx *= scale; ry *= scale }
        val numerator = rx * rx * ry * ry - rx * rx * dy * dy - ry * ry * dx * dx
        val denominator = rx * rx * dy * dy + ry * ry * dx * dx
        val factor = (if (large == sweep) -1.0 else 1.0) * sqrt(max(0.0, numerator / denominator))
        val middleX = factor * (rx * dy / ry)
        val middleY = factor * -(ry * dx / rx)
        val centerX = middleX + (x1 + x2) / 2.0
        val centerY = middleY + (y1 + y2) / 2.0
        val start = atan2((dy - middleY) / ry, (dx - middleX) / rx)
        var turn = atan2((-dy - middleY) / ry, (-dx - middleX) / rx) - start
        if (!sweep && turn > 0) turn -= 2 * Math.PI
        if (sweep && turn < 0) turn += 2 * Math.PI
        path.arcTo(RectF((centerX - rx).toFloat(), (centerY - ry).toFloat(), (centerX + rx).toFloat(), (centerY + ry).toFloat()),
            Math.toDegrees(start).toFloat(), Math.toDegrees(turn).toFloat())
    }
}
