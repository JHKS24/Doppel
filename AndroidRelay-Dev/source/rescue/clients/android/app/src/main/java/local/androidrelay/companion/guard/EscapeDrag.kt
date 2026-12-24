package local.androidrelay.companion.guard

import kotlin.math.abs
import kotlin.math.hypot

class EscapeDrag {
    data class Track(val startX: Float, val targetX: Float, val y: Float, val radius: Float, val touchRadius: Float) {
        val distance get() = targetX - startX
        fun startsAt(x: Float, y: Float) = hypot(x - startX, y - this.y) <= touchRadius
    }
    private var track: Track? = null
    private var offsetX = 0f
    private var startY = 0f
    private var pointer = -1
    var progress = 0f; private set
    var isDragging = false; private set
    var completed = false; private set

    fun down(x: Float, y: Float, id: Int, count: Int, target: Track) {
        reset()
        if (count != 1 || !x.isFinite() || !y.isFinite() || !target.distance.isFinite() ||
            target.distance <= 0 || target.radius <= 0 || !target.startsAt(x, y)) return
        track = target; pointer = id; offsetX = x - target.startX; startY = y; isDragging = true
    }

    fun move(x: Float, y: Float, id: Int, count: Int): Boolean {
        val target = track ?: return false
        if (!isDragging || completed) return false
        if (count != 1 || id != pointer || !x.isFinite() || !y.isFinite() ||
            abs(y - startY) > target.touchRadius * 2) { reset(); return false }
        val center = (x - offsetX).coerceIn(target.startX, target.targetX)
        progress = ((center - target.startX) / target.distance).coerceIn(0f, 1f)
        if (target.targetX - center > target.radius * .35f) return false
        progress = 1f; completed = true; isDragging = false
        return true
    }

    fun up(x: Float, y: Float, id: Int, count: Int): Boolean {
        val reached = move(x, y, id, count)
        if (!reached) reset()
        return reached
    }

    fun reset() { track = null; pointer = -1; isDragging = false; completed = false; progress = 0f }

    companion object {
        fun track(width: Float, height: Float, density: Float): Track {
            val radius = minOf(28f * density, width / 14f, height / 8f)
            val travel = minOf(92f * density, width * .26f)
            val y = height - minOf(112f * density, height * .30f)
            return Track(width / 2 - travel, width / 2 + travel, y, radius, radius + 18f * density)
        }
    }
}
