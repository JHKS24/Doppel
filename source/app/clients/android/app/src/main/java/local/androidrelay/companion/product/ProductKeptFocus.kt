package local.androidrelay.companion.product

import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.TextView

internal object ProductKeptFocus {
    fun redraw(list: ViewGroup, fill: () -> Unit) {
        val before = stops(list)
        val at = before.indexOfFirst { it.isAccessibilityFocused || it.isFocused }
        if (at < 0) return fill()
        val keyboard = before[at].isFocused
        val word = name(before[at])
        fill()
        list.post {
            val after = stops(list)
            val next = after.getOrNull(place(after.map(::name), at, word)) ?: return@post
            if (keyboard) next.requestFocus() else next.performAccessibilityAction(AccessibilityNodeInfo.ACTION_ACCESSIBILITY_FOCUS, null)
        }
    }

    fun place(names: List<String?>, at: Int, word: String?): Int =
        names.indices.filter { word != null && names[it] == word }.minByOrNull { kotlin.math.abs(it - at) } ?: at.coerceAtMost(names.lastIndex)

    private fun stops(view: View): List<View> = when {
        view.visibility != View.VISIBLE -> emptyList()
        view is ViewGroup -> (if (view.isFocusable) listOf(view) else emptyList()) + (0 until view.childCount).flatMap { stops(view.getChildAt(it)) }
        view.isFocusable -> listOf(view)
        else -> emptyList()
    }

    private fun name(view: View): String? = view.contentDescription?.toString() ?: (view as? TextView)?.text?.toString()
        ?: (view as? ViewGroup)?.let { group -> (0 until group.childCount).firstNotNullOfOrNull { name(group.getChildAt(it)) } }
}
