package local.androidrelay.companion.product

import android.app.Activity
import android.graphics.drawable.LayerDrawable
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout

internal class ProductMacCard(activity: Activity, ui: ProductBasicParts, press: () -> Unit) : FrameLayout(activity) {
    private val theme = ui.theme
    private val picture = ProductMacPicture(activity, theme, ProductMacPicture.Look.CARD)
    private val name = ui.text("", strong = true).apply {
        gravity = Gravity.CENTER
        maxLines = 2
        ellipsize = TextUtils.TruncateAt.END
    }
    private val line = ui.caption("").apply { gravity = Gravity.CENTER }
    private val mark = FrameLayout(activity).apply {
        background = theme.circle(theme.accent)
        addView(ProductGlyphView(activity, "check", theme.onAccent, ProductGlyphs.STROKE_BOLD), LayoutParams(theme.dp(14), theme.dp(14), Gravity.CENTER))
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    }
    private var chosen: Boolean? = null

    init {
        isFocusable = true
        setOnClickListener { press() }
        ui.radio(this, false)
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(theme.dp(6), theme.dp(18), theme.dp(6), theme.dp(16))
            addView(picture)
            addView(name, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(12) })
            addView(line, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(6) })
        }, LayoutParams(-1, -2))
        addView(mark, LayoutParams(theme.dp(22), theme.dp(22), Gravity.TOP or Gravity.END).apply { setMargins(0, theme.dp(10), theme.dp(10), 0) })
    }

    fun show(kind: MacKind, title: String, words: String, on: Boolean) {
        picture.kind = kind
        if (name.text.toString() != title) name.text = title
        if (line.text.toString() != words) line.text = words
        if (chosen == on) return
        chosen = on
        isSelected = on
        mark.visibility = if (on) View.VISIBLE else View.GONE
        name.setTextColor(if (on) theme.label else theme.secondary)
        val plain = theme.ripple(theme.surface, 16)
        background = if (!on) plain else LayerDrawable(arrayOf(plain, theme.rounded(android.graphics.Color.TRANSPARENT, 16).apply { setStroke(theme.dp(2), theme.accent) }))
    }
}
