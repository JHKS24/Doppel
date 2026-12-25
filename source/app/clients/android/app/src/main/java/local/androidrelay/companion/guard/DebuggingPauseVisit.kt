package local.androidrelay.companion.guard

import android.view.accessibility.AccessibilityEvent

internal class DebuggingPauseVisit(
    private val home: () -> Set<String>,
    private val shown: () -> Set<Int>,
    private val later: (Long) -> Unit,
    private val now: () -> Long,
    private val front: (String, (Boolean) -> Unit) -> Unit,
    private val leave: ((Boolean) -> Unit) -> Unit,
) {
    @Volatile private var apps: Set<String>? = null
    private var chosenWindows = emptySet<Int>()
    private var homeWindows = emptySet<Int>()
    private var recentsUntil = 0L
    private var looks = 0
    private var failures = 0
    private var asking = 0
    var inside = false; private set
    val on get() = apps != null

    fun plan(next: Set<String>, held: Boolean) {
        val value = next.takeIf { it.isNotEmpty() }
        val now = value != null && if (asking > 0) inside else held
        if (value == apps && now == inside) return
        apps = value
        inside = now
        chosenWindows = emptySet()
    }

    fun event(app: String, window: Int, change: Int) {
        val chosen = apps ?: return
        val picked = app in chosen
        if (!picked && !inside) return
        if (app in home()) { if (inside) homeSeen(window, change); return }
        if (!picked) return
        chosenWindows = chosenWindows + window
        if (inside) { if (homeWindows.isNotEmpty()) settle(SETTLE); return }
        inside = true
        failures = 0
        asking++
        front(app) { done -> asking--; if (!done) inside = false }
        if (homeWindows.isNotEmpty()) settle(OPENING)
    }

    private fun homeSeen(window: Int, change: Int) {
        homeWindows = (homeWindows + window).toList().takeLast(KEPT_WINDOWS).toSet()
        if (change and AccessibilityEvent.CONTENT_CHANGE_TYPE_PANE_APPEARED != 0) recentsUntil = now() + RECENTS
        else if (change and AccessibilityEvent.CONTENT_CHANGE_TYPE_PANE_DISAPPEARED != 0) recentsUntil = 0
        settle(SETTLE)
    }

    private fun settle(delay: Long) { looks = 0; later(delay) }

    fun look() {
        if (!inside) return
        val windows = shown()
        if (windows.none { it in homeWindows } || windows.any { it in chosenWindows }) {
            RETRIES.getOrNull(looks++)?.let(later)
            return
        }
        val recents = recentsUntil - now()
        if (recents > 0) { later(recents); return }
        inside = false
        chosenWindows = emptySet()
        asking++
        leave { done ->
            asking--
            if (done) failures = 0
            else if (!inside) {
                inside = true
                if (failures++ < MOST_FAILURES) later(AGAIN)
            }
        }
    }

    companion object {
        const val SETTLE = 700L
        const val OPENING = 3_000L
        const val RECENTS = 10_000L
        const val AGAIN = 3_000L
        val RETRIES = listOf(1_000L, 2_000L, 4_000L, 8_000L)
        private const val KEPT_WINDOWS = 8
        private const val MOST_FAILURES = 5
    }
}
