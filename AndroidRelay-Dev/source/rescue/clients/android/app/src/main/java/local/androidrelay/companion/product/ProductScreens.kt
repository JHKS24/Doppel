package local.androidrelay.companion.product

import android.app.Activity
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.widget.LinearLayout
import android.widget.ScrollView
import local.androidrelay.companion.UiText

internal object ProductScreens {
    fun frame(activity: Activity, ui: ProductComponents, title: String, body: View): View {
        val theme = ui.theme
        val root = ui.column(screen = true)
        root.addView(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(theme.dp(theme.gutter), 0, theme.dp(theme.gutter), 0)
            addView(ui.chevron(back = true, color = theme.label).apply {
                contentDescription = UiText.text("뒤로")
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
                isClickable = true
                isFocusable = true
                background = theme.ripple(theme.glass, 24, stroke = null)
                setOnClickListener { activity.finish() }
            }, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)))
            addView(ui.header(title).apply { setPadding(theme.dp(12), theme.dp(16), 0, theme.dp(12)) },
                LinearLayout.LayoutParams(0, -2, 1f))
        })
        root.addView(ScrollView(activity).apply {
            isFillViewport = true
            isVerticalScrollBarEnabled = false
            addView(body)
        }, LinearLayout.LayoutParams(-1, 0, 1f))
        ProductInsets.apply(activity, root)
        return root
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

internal fun styleProductField(view: android.widget.EditText, theme: ProductTheme) {
    view.setTextColor(theme.label)
    view.setHintTextColor(theme.secondary)
    view.highlightColor = theme.withAlpha(theme.accent, 70)
    view.textCursorDrawable = android.graphics.drawable.GradientDrawable().apply {
        setColor(theme.accent); setSize(theme.dp(2), 0)
    }
    view.background = theme.focusable(theme.withAlpha(theme.label, if (theme.dark) 16 else 9), 10, stroke = theme.divider)
    view.minHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
    view.setPadding(theme.dp(12), theme.dp(10), theme.dp(12), theme.dp(10))
}

internal fun themeProductPage(view: View, theme: ProductTheme) {
    val target = theme.dp(ProductTheme.MIN_TARGET_DP)
    when (view) {
        is android.widget.CompoundButton -> {
            view.setTextColor(theme.actionColors(theme.label))
            view.isAllCaps = false
            view.minHeight = target
            if (view is android.widget.Switch) {
                view.thumbTintList = theme.checkedColors(if (theme.dark) theme.label else theme.secondary)
                view.trackTintList = theme.checkedColors(theme.withAlpha(theme.secondary, 120))
            } else view.buttonTintList = theme.checkedColors(theme.secondary)
        }
        is android.widget.Button -> {
            view.setTextColor(theme.actionColors(theme.accent))
            view.isAllCaps = false
            view.stateListAnimator = null
            view.elevation = 0f
            view.minHeight = target
            view.minWidth = target
            view.background = theme.ripple(theme.withAlpha(theme.label, if (theme.dark) 16 else 9), 8, stroke = null)
        }
        is android.widget.EditText -> styleProductField(view, theme)
        is android.widget.TextView -> view.setTextColor(theme.label)
        is android.view.ViewGroup -> for (index in 0 until view.childCount) themeProductPage(view.getChildAt(index), theme)
    }
}
