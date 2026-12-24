package local.androidrelay.companion.product

internal class ReverseScreenGestureState {
    private val keys = mutableSetOf<Int>()
    private var pointer = false
    var pointerID = -1
    var button = 0
    var scrolling = false
    val empty get() = keys.isEmpty() && !pointer
    fun key(code: Int, down: Boolean): Boolean = if (down) keys.add(code) else keys.remove(code)
    fun pointer(value: Boolean) { pointer = value }
    fun touchDown(id: Int, selectedButton: Int) { pointerID = id; button = selectedButton; scrolling = false; pointer = true }
    fun touchReset() { pointerID = -1; scrolling = false; pointer = false }
    fun clear() { keys.clear(); touchReset() }
}
