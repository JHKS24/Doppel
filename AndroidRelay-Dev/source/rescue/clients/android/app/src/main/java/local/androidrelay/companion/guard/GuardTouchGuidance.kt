package local.androidrelay.companion.guard

internal class GuardTouchGuidance {
    enum class Action { DOWN, MOVE, UP, CANCEL, POINTER }
    data class Decision(val reveal: Boolean, val consume: Boolean, val interacting: Boolean)
    private var revealing = false
    fun reset() { revealing = false }
    fun handle(action: Action, visible: Boolean): Decision {
        val reveal = !visible && action == Action.DOWN
        if (reveal) revealing = true
        val consume = !visible || revealing
        val interacting = action != Action.UP && action != Action.CANCEL
        if (!interacting) revealing = false
        return Decision(reveal, consume, interacting)
    }
}
