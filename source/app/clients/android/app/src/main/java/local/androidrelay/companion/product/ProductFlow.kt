package local.androidrelay.companion.product

import android.app.Activity
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText

internal class ProductFlow(activity: Activity, private val ui: ProductComponents, private val name: String, back: () -> Unit) : LinearLayout(activity) {
    private val theme = ui.theme
    val picture = ProductConnectPicture(activity, theme)
    private val progress = ui.column()
    private val heading = ui.text("", ProductType.PAGE, strong = true).apply {
        isAccessibilityHeading = true
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private val words = ui.body("", theme.secondary)
    private val inner = ui.column()
    val body = ui.column()
    private val foot = ui.column()
    private var shown = 0 to 0

    init {
        orientation = VERTICAL
        background = theme.screen()
        accessibilityPaneTitle = name
        addView(LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = theme.dp(56)
            setPadding(theme.dp(12), 0, theme.dp(12), 0)
            addView(ui.iconButton("back", UiText.text("뒤로"), action = back))
        }, LayoutParams(-1, -2))
        val side = theme.dp(8)
        inner.setPadding(theme.dp(ProductTheme.GUTTER), theme.dp(8), theme.dp(ProductTheme.GUTTER), theme.dp(24))
        val beside = resources.configuration.run { screenHeightDp < LOW && screenWidthDp >= WIDE * fontScale }
        val texts = if (beside) ui.column() else inner
        if (beside) inner.addView(LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(picture, LayoutParams(theme.dp(PICTURE), -2).apply { marginEnd = theme.dp(18) })
            addView(texts, LayoutParams(0, -2, 1f))
        }) else inner.addView(picture, LayoutParams(-1, -2).apply { gravity = Gravity.CENTER_HORIZONTAL; bottomMargin = theme.dp(26) })
        texts.addView(progress)
        texts.addView(heading, LayoutParams(-1, -2).apply { setMargins(side, theme.dp(9), side, 0) })
        texts.addView(words, LayoutParams(-1, -2).apply { setMargins(side, theme.dp(12), side, 0) })
        inner.addView(body)
        addView(ProductPageScroll(activity).apply {
            addView(ProductPageBody(activity, theme.dp(ProductTheme.PAGE_WIDTH)).apply { addView(inner, LayoutParams(-1, -2)) },
                FrameLayout.LayoutParams(-1, -2, Gravity.CENTER_HORIZONTAL))
        }, LayoutParams(-1, 0, 1f))
        addView(ProductPageBody(activity, theme.dp(ProductTheme.PAGE_WIDTH)).apply {
            addView(foot.apply { setPadding(theme.dp(24), theme.dp(8), theme.dp(24), theme.dp(14)) }, LayoutParams(-1, -2))
        }, LayoutParams(-1, -2).apply { gravity = Gravity.CENTER_HORIZONTAL })
    }

    fun show(step: Int, total: Int, title: String, detail: String, selectable: Boolean = false) {
        if (shown != step to total) {
            shown = step to total
            progress.removeAllViews()
            if (step > 0) progress.addView(ui.steps(name, step, total))
        }
        if (heading.text.toString() != title) heading.text = title
        if (words.text.toString() != detail) words.text = detail
        words.setTextIsSelectable(selectable)
        words.visibility = if (detail.isEmpty()) View.GONE else View.VISIBLE
    }

    fun buttons(vararg views: View) {
        foot.removeAllViews()
        views.forEachIndexed { index, view -> foot.addView(view, LayoutParams(-1, -2).apply { if (index > 0) topMargin = theme.dp(8) }) }
    }

    private companion object {
        const val LOW = 480
        const val WIDE = 600
        const val PICTURE = 171
    }
}

internal class ProductCodeBoxes(activity: Activity, private val ui: ProductBasicParts, private val count: Int) : LinearLayout(activity) {
    private val theme = ui.theme
    private val boxes = List(count) {
        ui.digits("").apply {
            gravity = Gravity.CENTER
            minimumHeight = theme.dp(56)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
            importantForAutofill = IMPORTANT_FOR_AUTOFILL_NO
            isSaveEnabled = false
        }
    }

    init {
        boxes.forEachIndexed { index, box -> addView(box, LayoutParams(0, -2, 1f).apply { if (index > 0) marginStart = theme.dp(10) }) }
        show("")
    }

    fun low(on: Boolean) = boxes.forEach { it.minimumHeight = theme.dp(if (on) 44 else 56) }

    fun show(code: String) {
        boxes.forEachIndexed { index, box: TextView ->
            val digit = code.getOrNull(index)?.toString().orEmpty()
            if (box.text.toString() != digit) box.text = digit
            box.background = theme.line(if (index == code.length) theme.label else theme.off, 3)
        }
        contentDescription = UiText.format("6자리 코드, {0}자리 입력됨", code.length)
    }
}
