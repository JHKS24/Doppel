package local.androidrelay.companion.product.v4

import android.content.Context
import android.widget.LinearLayout
import local.androidrelay.companion.product.DoppReminderRules
import local.androidrelay.companion.product.DoppReminders
import local.androidrelay.companion.product.ProductKeptFocus

internal class V4Following(context: Context, private val read: () -> Any?, private val fill: (LinearLayout) -> Unit) : LinearLayout(context) {
    private var drawn: Any? = null
    private var stop: (() -> Unit)? = null
    private val midnight = Runnable { followDay() }
    var byMinute = false

    init {
        orientation = VERTICAL
        clipToPadding = false
        clipChildren = false
        draw()
    }

    fun fillEdge(side: Int) = apply { setPadding(side, 0, side, 0) }

    fun draw() {
        drawn = read()
        ProductKeptFocus.redraw(this) {
            removeAllViews()
            fill(this)
        }
    }

    private fun follow() { if (read() != drawn) draw() }

    private fun followDay() {
        removeCallbacks(midnight)
        val now = System.currentTimeMillis()
        val remaining = DoppReminderRules.dayEnd(now) - now
        postDelayed(midnight, if (byMinute && hasWindowFocus()) minOf(remaining, 60_000L) else remaining)
        follow()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        stop = DoppReminders.observe { follow() }
        followDay()
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(midnight)
        stop?.invoke()
        stop = null
        super.onDetachedFromWindow()
    }

    override fun onWindowFocusChanged(focused: Boolean) {
        super.onWindowFocusChanged(focused)
        if (focused) followDay()
    }
}
