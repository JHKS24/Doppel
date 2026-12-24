package local.androidrelay.companion.product

import android.graphics.Rect
import android.graphics.Region
import android.view.MotionEvent
import android.view.TouchDelegate
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo

internal class ProductReach(
    private val host: ViewGroup,
    private val area: (Rect) -> Unit,
    private val targets: () -> List<View>,
) : TouchDelegate(Rect(), host) {
    private val away = -2f * ViewConfiguration.get(host.context).scaledTouchSlop
    private val slop = ViewConfiguration.get(host.context).scaledTouchSlop
    private var taken: Pair<Rect, View>? = null

    fun reaches(): List<Pair<Rect, View>> {
        val room = Rect().also(area)
        if (room.isEmpty) return emptyList()
        val seats = targets().filter { it.isShown && (it.isClickable || it.isLongClickable) }.map { view ->
            view to Rect(0, 0, view.width, view.height).also { host.offsetDescendantRectToMyCoords(view, it) }
        }
        if (seats.isEmpty()) return emptyList()
        val down = seats.size > 1 && seats[1].second.top >= seats[0].second.bottom
        val line = seats.sortedBy { if (down) it.second.top else it.second.left }
        val parts = split(if (down) room.top else room.left, if (down) room.bottom else room.right,
            line.map { (_, seat) -> if (down) seat.top to seat.bottom else seat.left to seat.right })
        return line.mapIndexed { index, (view, _) ->
            val (from, to) = parts[index]
            (if (down) Rect(room.left, from, room.right, to) else Rect(from, room.top, to, room.bottom)) to view
        }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val x = event.x.toInt()
        val y = event.y.toInt()
        if (event.actionMasked == MotionEvent.ACTION_DOWN) taken = reaches().firstOrNull { it.first.contains(x, y) }
        val (reach, view) = taken ?: return false
        if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL) taken = null
        val seat = Rect(0, 0, view.width, view.height).also { host.offsetDescendantRectToMyCoords(view, it) }
        val near = Rect(reach).apply { inset(-slop, -slop) }.contains(x, y)
        val own = MotionEvent.obtain(event)
        if (near) own.setLocation((event.x - seat.left).coerceIn(0f, view.width - 1f), (event.y - seat.top).coerceIn(0f, view.height - 1f))
        else own.setLocation(away, away)
        return try { view.dispatchTouchEvent(own) } finally { own.recycle() }
    }

    override fun getTouchDelegateInfo(): AccessibilityNodeInfo.TouchDelegateInfo {
        val found = reaches().associate { (reach, view) -> Region(reach) to view }
        return if (found.isEmpty()) super.getTouchDelegateInfo() else AccessibilityNodeInfo.TouchDelegateInfo(found)
    }

    companion object {
        fun split(from: Int, to: Int, seats: List<Pair<Int, Int>>): List<Pair<Int, Int>> = seats.indices.map { index ->
            val start = if (index == 0) from else (seats[index - 1].second + seats[index].first) / 2
            val end = if (index == seats.lastIndex) to else (seats[index].second + seats[index + 1].first) / 2
            start to end
        }

        fun pressable(view: View): List<View> = if (view.isClickable) listOf(view)
            else (view as? ViewGroup)?.let { group -> (0 until group.childCount).flatMap { pressable(group.getChildAt(it)) } }.orEmpty()
    }
}
