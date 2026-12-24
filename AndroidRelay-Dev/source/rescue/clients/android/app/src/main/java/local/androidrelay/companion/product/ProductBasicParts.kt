package local.androidrelay.companion.product

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.StateListDrawable
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.text.style.RelativeSizeSpan
import android.text.style.TypefaceSpan
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.Space
import android.widget.TextView

internal enum class ProductButtonLook { MAIN, GHOST, SMALL, LINK }

internal abstract class ProductBasicParts(protected val activity: Activity, val theme: ProductTheme) {
    fun column(screen: Boolean = false) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        clipChildren = false
        clipToPadding = false
        if (screen) background = theme.screen()
    }

    fun text(value: CharSequence, size: Float = ProductType.BODY, color: Int = theme.label, strong: Boolean = false): TextView =
        ProductLabel(activity).apply {
            text = value
            setTextColor(color)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
            typeface = ProductType.face(size, strong)
            letterSpacing = ProductType.tracking(size)
            includeFontPadding = false
            setFallbackLineSpacing(false)
            setLineSpacing(0f, ProductType.LINE)
            ProductText.phraseBreaks(this)
        }

    fun charging(words: String, charge: String): CharSequence = android.text.SpannableStringBuilder(words).apply {
        val at = words.indexOf(charge).coerceAtLeast(0)
        insert(at, "\uFFFC\u2009")
        val bolt = ProductGlyphDrawable("bolt", theme.warning, theme.dp(14), theme.px(1f))
        setSpan(android.text.style.ImageSpan(bolt, android.text.style.ImageSpan.ALIGN_CENTER), at, at + 1, android.text.Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    }

    fun body(value: CharSequence, color: Int = theme.label) = text(value, color = color)
    fun heading(value: CharSequence) = text(value, ProductType.SHEET, strong = true).apply { isAccessibilityHeading = true }
    fun figure(value: CharSequence) = text(value, ProductType.PAGE, strong = true).apply { fontFeatureSettings = TABULAR }
    fun bigFigure(value: CharSequence) = text(value, ProductType.FIGURE).apply { fontFeatureSettings = TABULAR }
    fun digits(value: CharSequence) = text(value, ProductType.DIGITS).apply { fontFeatureSettings = TABULAR }
    fun line(value: CharSequence) = text(value, ProductType.VALUE, theme.secondary)
    fun caption(value: CharSequence) = text(value, ProductType.CAPTION, theme.secondary)

    fun noted(value: CharSequence, note: CharSequence, size: Float = ProductType.BODY, noteSize: Float = ProductType.CAPTION): CharSequence =
        SpannableStringBuilder(value).append("  ").append(note).apply {
            listOf(RelativeSizeSpan(noteSize / size), ForegroundColorSpan(theme.secondary), TypefaceSpan(ProductType.face(false)))
                .forEach { setSpan(it, value.length + 2, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
        }

    fun note(value: CharSequence) = caption(value).apply {
        setLineSpacing(0f, NOTE_LINE)
        setPadding(theme.dp(TEXT_INSET), theme.dp(10), theme.dp(TEXT_INSET), 0)
    }

    fun sectionCaption(value: CharSequence) = text(value, ProductType.CAPTION, theme.secondary, strong = true).apply {
        isAccessibilityHeading = true
        setPadding(theme.dp(TEXT_INSET), theme.dp(28), theme.dp(TEXT_INSET), theme.dp(11))
        layoutParams = LinearLayout.LayoutParams(-1, -2)
    }

    fun empty(value: CharSequence) = line(value).apply {
        setPadding(theme.dp(8), theme.dp(12), theme.dp(8), theme.dp(12))
        layoutParams = LinearLayout.LayoutParams(-1, -2)
    }

    fun space(height: Int) = Space(activity).apply {
        layoutParams = LinearLayout.LayoutParams(1, theme.dp(height))
    }

    fun selectable(view: TextView) = view.apply { setTextIsSelectable(true) }

    private fun button(title: String, look: ProductButtonLook, danger: Boolean, action: () -> Unit) =
        text(title, if (look == ProductButtonLook.SMALL || look == ProductButtonLook.LINK) ProductType.VALUE else ProductType.BODY, strong = true).apply {
            gravity = Gravity.CENTER
            isFocusable = true
            setOnClickListener { action() }
            styleButton(this, look, danger)
        }

    fun styleButton(view: TextView, look: ProductButtonLook, danger: Boolean = false) {
        (view as? ProductLabel)?.isLink = look == ProductButtonLook.LINK
        val ink = when {
            danger -> theme.danger
            look == ProductButtonLook.MAIN -> theme.onStrong
            look == ProductButtonLook.LINK -> theme.link
            else -> theme.label
        }
        val tall = look == ProductButtonLook.MAIN || look == ProductButtonLook.GHOST
        val side = theme.dp(when (look) { ProductButtonLook.LINK -> 8; ProductButtonLook.SMALL -> 14; else -> 16 })
        view.setTextColor(theme.actionColors(ink))
        view.minimumHeight = theme.dp(if (tall) BUTTON_HEIGHT else ProductTheme.MIN_TARGET_DP)
        view.minimumWidth = theme.dp(if (look == ProductButtonLook.SMALL) 58 else ProductTheme.MIN_TARGET_DP)
        view.background = when (look) {
            ProductButtonLook.MAIN -> faded(theme.strong, BUTTON_RADIUS)
            ProductButtonLook.GHOST -> theme.ripple(Color.TRANSPARENT, BUTTON_RADIUS, theme.off)
            ProductButtonLook.SMALL -> theme.inset(theme.ripple(Color.TRANSPARENT, SMALL_RADIUS, theme.off), 3)
            ProductButtonLook.LINK -> theme.ripple(Color.TRANSPARENT, BUTTON_RADIUS)
        }
        view.setPadding(side, theme.dp(8), side, theme.dp(8))
    }

    private fun faded(fill: Int, radius: Int) = StateListDrawable().apply {
        addState(intArrayOf(-android.R.attr.state_enabled), theme.rounded(theme.tile, radius))
        addState(intArrayOf(), theme.ripple(fill, radius))
    }

    fun mainButton(title: String, action: () -> Unit) = button(title, ProductButtonLook.MAIN, false, action).apply {
        setTextColor(theme.actionColors(theme.onStrong, theme.withAlpha(theme.label, ProductTheme.DISABLED_ALPHA)))
    }

    fun ghostButton(title: String, danger: Boolean = false, action: () -> Unit) = button(title, ProductButtonLook.GHOST, danger, action)
    fun smallButton(title: String, action: () -> Unit) = button(title, ProductButtonLook.SMALL, false, action)
    fun link(title: String, action: () -> Unit) = button(title, ProductButtonLook.LINK, false, action)

    fun showOn(button: TextView, on: Boolean) {
        button.isSelected = on
        button.setTextColor(theme.actionColors(if (on) theme.link else theme.secondary))
        button.background = theme.inset(theme.ripple(if (on) theme.pick else Color.TRANSPARENT, SMALL_RADIUS, if (on) null else theme.off), 3)
        button.setPadding(theme.dp(14), theme.dp(8), theme.dp(14), theme.dp(8))
    }

    fun iconButton(name: String, label: String, color: Int = theme.label, size: Int = 24, action: () -> Unit) = ProductIconFrame(activity).apply {
        isFocusable = true
        contentDescription = label
        tooltipText = label
        minimumWidth = theme.dp(ProductTheme.MIN_TARGET_DP)
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        background = theme.ripple(Color.TRANSPARENT, 24)
        setOnClickListener { action() }
        addView(ProductGlyphView(activity, name, color), FrameLayout.LayoutParams(theme.dp(size), theme.dp(size), Gravity.CENTER))
        layoutParams = LinearLayout.LayoutParams(theme.dp(ProductTheme.MIN_TARGET_DP), theme.dp(ProductTheme.MIN_TARGET_DP))
    }

    fun showIcon(view: FrameLayout, name: String, label: String, color: Int, fill: Int? = null) {
        val glyph = view.getChildAt(0) as ProductGlyphView
        if (glyph.name == name && glyph.color == color && view.contentDescription == label) return
        glyph.name = name
        glyph.color = color
        view.contentDescription = label
        view.tooltipText = label
        view.background = theme.ripple(fill ?: Color.TRANSPARENT, 24)
    }

    fun actionRow(vararg views: View) = ProductEqualRow(activity, theme.dp(8), theme.dp(8)).apply {
        views.forEach { addView(it) }
    }

    fun segments(labels: List<String>, selected: Int, name: String? = null, pick: (Int) -> Unit) =
        ProductSegments(activity, this, labels, pick).apply {
            contentDescription = name
            show(selected)
        }

    fun tabs(labels: List<String>, selected: Int, pick: (Int) -> Unit) =
        ProductTabs(activity, this, labels, pick).apply { show(selected) }

    fun radio(view: View, selected: Boolean) {
        view.isSelected = selected
        view.accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.RadioButton"
                info.isCheckable = true
                info.isChecked = host.isSelected
            }
        }
    }

    companion object {
        const val TABULAR = "tnum"
        const val TEXT_INSET = 18
        const val BUTTON_HEIGHT = 50
        const val BUTTON_RADIUS = 12
        const val SMALL_RADIUS = 9
        private const val NOTE_LINE = 1.25f
    }
}
