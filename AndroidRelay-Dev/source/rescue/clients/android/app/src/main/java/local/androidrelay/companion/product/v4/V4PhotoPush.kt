package local.androidrelay.companion.product.v4

import kotlin.math.abs

internal class V4PhotoPush<K>(private val chosen: MutableSet<K>, private val holdMs: Long, private val unit: Float) {
    enum class Stage { IDLE, DOWN, PICKED, UP }
    enum class Act { NONE, PICK, LIFT, LEAVE, CROSS, BACK }
    enum class End { NONE, TAP, KEEP, SEND, RETURN }
    data class Point(val x: Float, val y: Float, val at: Long)

    var stage = Stage.IDLE
        private set
    var photo: K? = null
        private set
    var items: List<K> = emptyList()
        private set
    var over = false
        private set
    var hurried = false
        private set
    var speedX = 0f
        private set
    var speedY = 0f
        private set
    val last: Point? get() = trail.last
    val holds: Boolean get() = stage == Stage.PICKED || stage == Stage.UP
    val filled: Float get() {
        val now = last ?: return 0f
        val start = maxOf(first.y, line + FILL_FROM * unit)
        return ((start - now.y) / (start - line).coerceAtLeast(1f)).coerceIn(0f, 1f)
    }

    private var first = Point(0f, 0f, 0)
    var line = 0f
        private set
    private var due = 0L
    private var mayHurry = true
    private var added = false
    private val trail = V4Trail()

    fun down(photo: K, at: Point, line: Float, mayHurry: Boolean = true, rise: Int = RISE) {
        this.photo = photo
        this.line = minOf(line, at.y - rise * unit)
        this.mayHurry = mayHurry
        first = at
        trail.start(at)
        due = at.at + holdMs
        added = false
        over = false
        speedX = 0f
        speedY = 0f
        items = emptyList()
        stage = Stage.DOWN
    }

    fun wait(now: Long): Long? = if (stage == Stage.DOWN || stage == Stage.PICKED) (due - now).coerceAtLeast(0) else null

    fun hold(now: Long): Act {
        val photo = photo ?: return Act.NONE
        if (now < due) return Act.NONE
        return when (stage) {
            Stage.DOWN -> {
                val alone = chosen.isEmpty()
                chosen += photo
                if (!alone) lift(chosen.toList(), hurried = false) else {
                    stage = Stage.PICKED
                    due = now + MORE_MS
                    Act.PICK
                }
            }
            Stage.PICKED -> lift(chosen.toList(), hurried = false)
            else -> Act.NONE
        }
    }

    fun move(at: Point): Act {
        val photo = photo ?: return Act.NONE
        trail.add(at)
        val up = first.y - at.y
        val side = abs(at.x - first.x)
        return when (stage) {
            Stage.IDLE -> Act.NONE
            Stage.DOWN -> when {
                mayHurry && up > START * unit && up > side -> {
                    val going = group(chosen, photo)
                    if (chosen.isNotEmpty()) added = chosen.add(photo)
                    lift(going, hurried = true)
                }
                side > ASIDE * unit || abs(up) > ASIDE * unit -> { leave(); Act.LEAVE }
                else -> Act.NONE
            }
            Stage.PICKED -> if (up > START * unit) lift(chosen.toList(), hurried = false) else Act.NONE
            Stage.UP -> {
                val now = at.y < line
                if (now == over) Act.NONE else { over = now; if (now) Act.CROSS else Act.BACK }
            }
        }
    }

    fun up(at: Point): End {
        trail.add(at)
        return when (stage) {
            Stage.IDLE -> End.NONE
            Stage.DOWN -> { leave(); End.TAP }
            Stage.PICKED -> { leave(); End.KEEP }
            Stage.UP -> {
                speedX = trail.speedX
                speedY = trail.speedY
                val speed = -speedY / unit
                val rise = first.y - at.y
                val flung = speed > FLING && rise > RISE * unit && rise > abs(at.x - first.x)
                if (flung || at.y < line && speed > -THROWN_BACK) End.SEND else { settle(false); End.RETURN }
            }
        }
    }

    fun settle(sent: Boolean) {
        if (stage == Stage.UP) {
            if (sent) chosen.removeAll(items.toSet())
            else if (added) photo?.let { chosen.remove(it) }
        }
        leave()
    }

    fun leave() { stage = Stage.IDLE; added = false; over = false }

    private fun lift(items: List<K>, hurried: Boolean): Act {
        this.items = items
        this.hurried = hurried
        stage = Stage.UP
        over = (trail.last ?: first).y < line
        return Act.LIFT
    }

    companion object {
        const val MORE_MS = 400L
        const val START = 8
        const val ASIDE = 10
        const val RISE = 24
        const val FLING = 400f
        const val THROWN_BACK = 600f
        private const val FILL_FROM = 40

        fun <K> group(chosen: Set<K>, photo: K): List<K> = (chosen + photo).toList()
    }
}
