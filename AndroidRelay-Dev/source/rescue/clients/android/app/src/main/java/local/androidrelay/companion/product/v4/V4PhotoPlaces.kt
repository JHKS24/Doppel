package local.androidrelay.companion.product.v4

import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.roundToInt

internal class V4Trail {
    private val points = ArrayDeque<V4PhotoPush.Point>()
    val last: V4PhotoPush.Point? get() = points.lastOrNull()
    val speedX: Float get() = speed { it.x }
    val speedY: Float get() = speed { it.y }

    fun start(at: V4PhotoPush.Point) {
        points.clear()
        points += at
    }

    fun add(at: V4PhotoPush.Point) {
        points += at
        while (points.size > 2 && at.at - points.first().at > KEPT_MS) points.removeFirst()
    }

    private fun speed(side: (V4PhotoPush.Point) -> Float): Float {
        val end = last ?: return 0f
        val from = points.first { end.at - it.at <= KEPT_MS }
        return (side(end) - side(from)) * 1_000f / (end.at - from.at).coerceAtLeast(1)
    }

    private companion object { const val KEPT_MS = 90L }
}

internal class V4PhotoPlaces(val strip: Float, private val gap: Float, var side: Float, private val wish: Float) {
    enum class At { STRIP, BETWEEN, GRID }

    data class Way(val at: At, val alpha: Float)

    var wide = 0f
    var count = 0
    private val room get() = (wide - 2 * side).coerceAtLeast(strip)
    private val next get() = strip + gap
    val columns get() = maxOf(LEAST, ((room + gap) / (wish + gap)).roundToInt())
    val cell get() = (room - gap * (columns - 1)) / columns
    val step get() = cell + gap
    val stripEnd get() = (2 * side + count * next - gap - wide).coerceAtLeast(0f)

    fun gridEnd(tall: Float) = ((count + columns - 1) / columns * step - tall).coerceAtLeast(0f)

    fun stripLeft(place: Int) = side + place * next

    fun gridLeft(place: Int) = side + place % columns * step

    fun gridTop(place: Int) = place / columns * step

    fun stripSpan(from: Float) = inside(floor((from - side) / next).toInt() - 1, floor((from + wide - side) / next).toInt() + 1)

    fun gridSpan(from: Float, tall: Float) = inside((floor(from / step).toInt() - 1) * columns, (floor((from + tall) / step).toInt() + 2) * columns - 1)

    fun leadRow(from: Float) = (from / step).roundToInt()

    fun firstInStrip(from: Float) = ceil(from / next - PEEK).toInt().coerceIn(0, (count - 1).coerceAtLeast(0))

    fun firstInGrid(from: Float) = (ceil(from / step - PEEK).toInt() * columns).coerceIn(0, (count - 1).coerceAtLeast(0))

    fun opened(from: Float, tall: Float) = gridTop(firstInStrip(from)).coerceAtMost(gridEnd(tall))

    fun folded(from: Float) = (firstInGrid(from) * next).coerceAtMost(stripEnd)

    private fun inside(first: Int, last: Int) = first.coerceAtLeast(0)..last.coerceAtMost(count - 1)

    companion object {
        private const val LEAST = 4
        private const val PEEK = .25f
        private const val SWAPS = .2f

        fun way(inStrip: Boolean, inLead: Boolean, inGrid: Boolean, open: Float): Way = when {
            open == 0f -> Way(At.STRIP, if (inStrip) 1f else 0f)
            open == 1f -> Way(At.GRID, if (inGrid) 1f else 0f)
            inStrip && inLead -> Way(At.BETWEEN, 1f)
            inStrip && open < SWAPS -> Way(At.STRIP, 1f - open / SWAPS)
            !inGrid -> Way(At.GRID, 0f)
            inStrip -> Way(At.GRID, ((open - SWAPS) / .3f).coerceAtMost(1f))
            else -> Way(At.GRID, (open * 3.5f).coerceAtMost(1f))
        }
    }
}
