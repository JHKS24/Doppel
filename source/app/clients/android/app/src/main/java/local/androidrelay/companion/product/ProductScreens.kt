package local.androidrelay.companion.product

import android.app.Activity
import android.view.View
import android.view.WindowInsets

internal object ProductScreens {
    fun frame(activity: Activity, ui: ProductComponents, title: String, body: View): View {
        val page = ui.page(title) { activity.finish() }
        page.body.addView(body)
        ProductInsets.apply(activity, page)
        return page
    }
}

internal object ProductInsets {
    data class Edges(val left: Int, val top: Int, val right: Int, val bottom: Int)

        fun padding(safe: Edges, imeBottom: Int) = safe.copy(bottom = maxOf(safe.bottom, imeBottom))

        fun union(a: Edges, b: Edges) = Edges(maxOf(a.left, b.left), maxOf(a.top, b.top), maxOf(a.right, b.right), maxOf(a.bottom, b.bottom))

    fun edges(insets: WindowInsets): Edges = if (android.os.Build.VERSION.SDK_INT >= 30) {
        val safe = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
        padding(Edges(safe.left, safe.top, safe.right, safe.bottom), insets.getInsets(WindowInsets.Type.ime()).bottom)
    } else {
        @Suppress("DEPRECATION")
        val bars = Edges(insets.systemWindowInsetLeft, insets.systemWindowInsetTop, insets.systemWindowInsetRight,
            insets.systemWindowInsetBottom)
        val cutout = insets.displayCutout?.let { Edges(it.safeInsetLeft, it.safeInsetTop, it.safeInsetRight, it.safeInsetBottom) }
        if (cutout == null) bars else union(bars, cutout)
    }

        fun apply(activity: Activity, view: View, base: Edges = Edges(0, 0, 0, 0)) {
        @Suppress("DEPRECATION")
        activity.window.setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        view.setOnApplyWindowInsetsListener { target, insets ->
            val edges = edges(insets)
            target.setPadding(base.left + edges.left, base.top + edges.top, base.right + edges.right, base.bottom + edges.bottom)
            insets
        }
        view.requestApplyInsets()
    }
}
