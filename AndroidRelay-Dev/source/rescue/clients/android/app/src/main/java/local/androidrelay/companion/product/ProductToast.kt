package local.androidrelay.companion.product

import android.app.Activity
import android.app.Dialog
import android.graphics.Paint
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import local.androidrelay.companion.R
import kotlin.math.roundToInt

internal object ProductToast {
    private const val PLAIN_MS = 3_500
    private const val ACTION_MS = 6_000
    private const val ABOVE_BOTTOM = 104
    private val handler = Handler(Looper.getMainLooper())

    fun show(activity: Activity, over: Dialog?, ui: ProductBasicParts, message: String, action: String?, run: (() -> Unit)?, gone: (() -> Unit)? = null) {
        if (activity.isFinishing || activity.isDestroyed) return
        val theme = ui.theme
        val window = over?.takeIf { it.isShowing }?.window ?: activity.window
        val host = window.findViewById<FrameLayout>(android.R.id.content)
        hide(host)
        val bar = LinearLayout(activity).apply {
            id = R.id.product_toast
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = theme.dp(42)
            background = theme.rounded(theme.strong, 10)
            elevation = theme.dp(2).toFloat()
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            setOnTouchListener { _, _ -> true }
            addView(ui.text(message, ProductType.VALUE, theme.onStrong).apply { setPadding(theme.dp(16), theme.dp(10), theme.dp(16), theme.dp(10)) },
                LinearLayout.LayoutParams(-2, -2, 1f))
            if (action != null && run != null) addView(ui.link(action) {
                run()
                (parent as? FrameLayout)?.removeView(this)
            }.apply {
                setTextColor(theme.onStrong)
                paintFlags = paintFlags or Paint.UNDERLINE_TEXT_FLAG
                setPadding(theme.dp(4), theme.dp(8), theme.dp(16), theme.dp(8))
                maxWidth = (resources.displayMetrics.widthPixels * VALUE_SHARE).roundToInt()
            })
        }
        if (gone != null) bar.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) {}
            override fun onViewDetachedFromWindow(view: View) = gone()
        })
        host.addView(bar, FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply {
            setMargins(theme.dp(24), 0, theme.dp(24), theme.dp(ABOVE_BOTTOM) + bottomInset(host))
        })
        val time = if (action != null && run != null) ACTION_MS else PLAIN_MS
        val wanted = activity.getSystemService(AccessibilityManager::class.java).getRecommendedTimeoutMillis(time,
            AccessibilityManager.FLAG_CONTENT_TEXT or if (action != null) AccessibilityManager.FLAG_CONTENT_CONTROLS else 0)
        handler.postDelayed({ (bar.parent as? FrameLayout)?.removeView(bar) }, wanted.toLong())
    }

    private fun hide(host: View) {
        val bar = host.findViewById<View>(R.id.product_toast) ?: return
        (bar.parent as? FrameLayout)?.removeView(bar)
    }

    private fun bottomInset(host: View): Int {
        val inset = host.rootWindowInsets?.let { ProductInsets.edges(it).bottom } ?: return 0
        val place = IntArray(2)
        host.getLocationInWindow(place)
        return (inset - (host.rootView.height - place[1] - host.height)).coerceAtLeast(0)
    }
}
