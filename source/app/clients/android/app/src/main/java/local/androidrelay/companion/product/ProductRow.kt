package local.androidrelay.companion.product

import android.app.Activity
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.CompoundButton
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText

internal const val VALUE_SHARE = 0.44f

internal enum class ProductState(private val key: String) {
    ALLOWED("허용됨"), REQUIRED("허용 필요"), ON("켜짐"), OFF("꺼짐"), UNKNOWN("확인 전");

    val label get() = UiText.text(key)

    companion object {
        fun permission(granted: Boolean?) = when (granted) {
            true -> ALLOWED
            false -> REQUIRED
            null -> UNKNOWN
        }

        fun feature(enabled: Boolean) = if (enabled) ON else OFF
    }
}

internal enum class ProductMark(val glyph: String?, val size: Int = 19) {
    NONE(null), PAGE("chev"), CHOOSE("choose"), OUTSIDE("external"), FOLD("down"), CHOSEN("check", 23)
}

internal enum class ProductPlace(val start: Int, val end: Int, val lineEnd: Int, val room: Int = 9, val tall: Int = 60) {
    PANEL(18, 14, 0), SHEET(24, 24, 0), LIST(8, 8, 8), HOME(8, 8, 8, 4, 56), EDGE(24, 24, 24), HOME_EDGE(24, 24, 24, 4, 56);

    val round get() = if (this == LIST || this == HOME) 12 else 0
}

internal object ProductDisabledLook {
    enum class Part { WHOLE, CONTROL, TITLE, REASON }
    fun alpha(enabled: Boolean, part: Part): Float = if (enabled) 1f else when (part) {
        Part.WHOLE, Part.CONTROL -> ProductTheme.DISABLED
        Part.TITLE -> .72f
        Part.REASON -> 1f
    }
}

internal class ProductRow(
    activity: Activity,
    private val ui: ProductBasicParts,
    titleText: CharSequence,
    detailText: CharSequence,
    private val mark: ProductMark,
    private val leading: View?,
    private val trailing: View?,
    danger: Boolean,
    private val action: (() -> Unit)?,
) : LinearLayout(activity) {
    private val theme = ui.theme
    val title = ui.text(titleText, color = if (danger) theme.danger else theme.label)
    val detail = ui.caption(detailText).apply { visibility = if (detailText.isEmpty()) GONE else VISIBLE }
    val value = ui.text("", ProductType.VALUE, if (mark == ProductMark.CHOOSE) theme.link else theme.secondary).apply {
        gravity = Gravity.END
        fontFeatureSettings = ProductBasicParts.TABULAR
        visibility = GONE
    }
    val toggle = trailing as? ProductToggle
    private val words = ProductInkColumn(activity)
    private val markView = mark.glyph?.let { ProductGlyphView(activity, it, if (mark == ProductMark.PAGE || mark == ProductMark.OUTSIDE || mark == ProductMark.FOLD) theme.secondary else theme.link) }
    private val under = theme.roomForControls < STACK_DP
    private var baseDetail: CharSequence = detailText
    private val buttonUnder = under && trailing is TextView && trailing !is CompoundButton && trailing.isClickable
    private var leads = false
    private var place = ProductPlace.PANEL

    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        stand()
        if (leading != null) addView(leading, LayoutParams(leading.layoutParams ?: LayoutParams(-2, -2)).apply { marginEnd = theme.dp(GAP) })
        words.addView(title, LayoutParams(-1, -2))
        words.addView(detail, LayoutParams(-1, -2).apply { topMargin = theme.dp(5) })
        if (under) {
            value.gravity = Gravity.START
            words.addView(value, LayoutParams(-1, -2).apply { topMargin = theme.dp(3) })
        } else value.maxWidth = (activity.resources.displayMetrics.widthPixels * VALUE_SHARE).toInt()
        addView(words, LayoutParams(0, -2, 1f))
        if (!under) addView(value, LayoutParams(-2, -2).apply { marginStart = theme.dp(GAP) })
        if (toggle != null && action != null) addView(View(activity).apply { setBackgroundColor(theme.off) },
            LayoutParams(theme.dp(1).coerceAtLeast(1), theme.dp(26)).apply { marginStart = theme.dp(GAP) })
        if (buttonUnder) words.addView(trailing, LayoutParams(-2, -2).apply {
            topMargin = theme.dp(10)
            bottomMargin = theme.dp(4)
        }) else if (trailing != null) addView(trailing, LayoutParams(-2, -2).apply {
            marginStart = theme.dp(GAP) - if (toggle != null) theme.dp(ProductToggleGeometry.SIDE) else 0
            if (toggle != null) marginEnd = -theme.dp(ProductToggleGeometry.SIDE)
            if (trailing is ProductIconFrame) {
                marginStart = theme.dp(GAP) - theme.dp(ICON_SIDE)
                marginEnd = -iconPull(trailing)
            }
            if (trailing is ProductCheck) {
                marginStart = 0
                marginEnd = -theme.dp(11)
            }
            if (toggle != null || trailing is ProductCheck) {
                topMargin = -theme.dp(4)
                bottomMargin = -theme.dp(4)
            }
        })
        markView?.let { view ->
            addView(view, LayoutParams(theme.dp(mark.size), theme.dp(mark.size)).apply {
                marginStart = theme.dp(GAP)
                marginEnd = -theme.dp(if (mark == ProductMark.CHOSEN) 2 else 4)
            })
        }
        if (action != null) {
            isFocusable = true
            setOnClickListener { action.invoke() }
        } else if (toggle != null) wholeSwitch(toggle)
        if (trailing != null) touchDelegate = ProductReach(this, ::besideWords) { ProductReach.pressable(trailing) }
        place(ProductPlace.PANEL)
        paint()
    }

    private fun iconPull(icon: ProductIconFrame): Int {
        val glyph = icon.getChildAt(0) as ProductGlyphView
        val size = glyph.layoutParams.width
        val ink = (theme.dp(ProductTheme.MIN_TARGET_DP) - size) / 2 + ProductGlyphs.horizontalInset(glyph.name, size)
        val mark = ProductGlyphs.horizontalInset("chev", theme.dp(ProductMark.PAGE.size)) - theme.dp(4)
        return (ink - mark).toInt().coerceIn(0, theme.dp(ProductPlace.PANEL.end))
    }

    private fun wholeSwitch(switch: ProductToggle) {
        switch.isClickable = false
        switch.isFocusable = false
        switch.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        isFocusable = true
        setOnClickListener { if (switch.isEnabled) switch.toggle() }
        accessibilityDelegate = object : AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.Switch"
                info.isCheckable = true
                info.isChecked = switch.isChecked
                info.isEnabled = host.isEnabled && switch.isEnabled
            }
        }
    }

    private fun besideWords(area: android.graphics.Rect) {
        val end = trailing ?: return
        val seat = android.graphics.Rect(0, 0, end.width, end.height).also { offsetDescendantRectToMyCoords(end, it) }
        val near = theme.dp(6)
        if (buttonUnder) area.set(seat.left - near, seat.top - near, seat.right + near, height)
        else area.set(if (toggle != null && action != null) seat.left else seat.left - near, 0, width, height)
    }

    private fun stand() {
        val height = theme.dp(if (leads) 78 else if (detail.visibility == VISIBLE) place.tall else place.tall - 2)
        if (minimumHeight != height) minimumHeight = height
    }

    fun place(place: ProductPlace) {
        val moved = this.place.round != place.round
        this.place = place
        if (moved) paint()
        setPadding(theme.dp(place.start), theme.dp(place.room), theme.dp(place.end), theme.dp(place.room))
        stand()
    }

    private fun paint() {
        val top = paddingTop
        val start = paddingLeft
        val end = paddingRight
        background = if (mark == ProductMark.CHOSEN || isClickable) theme.ripple(if (mark == ProductMark.CHOSEN || isSelected) theme.pick else Color.TRANSPARENT, place.round) else null
        if (mark == ProductMark.CHOSEN) title.typeface = ProductType.face(true)
        setPadding(start, top, end, top)
    }

    fun lead() {
        title.setTextSize(android.util.TypedValue.COMPLEX_UNIT_SP, ProductType.NAME)
        title.letterSpacing = ProductType.tracking(ProductType.NAME)
        title.typeface = ProductType.face(true)
        leads = true
        if (under) leading?.visibility = GONE
        stand()
    }

    fun showDetail(words: CharSequence, color: Int = theme.secondary) {
        if (detail.text.toString() != words.toString()) detail.text = words
        if (detail.currentTextColor != color) detail.setTextColor(color)
        val shown = if (words.isEmpty()) GONE else VISIBLE
        if (detail.visibility != shown) detail.visibility = shown
        stand()
    }

    fun showValue(words: CharSequence?, color: Int? = null) {
        val next = words ?: ""
        if (value.text.toString() != next.toString()) value.text = next
        if (color != null && value.currentTextColor != color) value.setTextColor(color)
        val shown = if (words.isNullOrEmpty()) GONE else VISIBLE
        if (value.visibility != shown) value.visibility = shown
    }

    fun showState(state: ProductState, reason: CharSequence? = null) {
        if (reason != null) baseDetail = reason
        if (trailing == null) {
            showValue(state.label, when (state) {
                ProductState.REQUIRED -> theme.warning
                else -> theme.secondary
            })
            showDetail(baseDetail)
        } else if (state == ProductState.REQUIRED) showDetail(if (baseDetail.isEmpty()) state.label else baseDetail, theme.warning)
        else showDetail(baseDetail)
    }

    fun showChosen(on: Boolean) {
        if (isSelected == on) return
        isSelected = on
        val top = paddingTop
        val start = paddingLeft
        val end = paddingRight
        background = theme.ripple(if (on) theme.pick else Color.TRANSPARENT, place.round)
        setPadding(start, top, end, top)
    }

    fun showPicked(on: Boolean) {
        (trailing as? ProductCheck)?.isChecked = on
        showChosen(on)
    }

    fun showMark(on: Boolean) { markView?.visibility = if (on) VISIBLE else INVISIBLE }

    fun pressable(on: Boolean) {
        isClickable = on
        isFocusable = on
        showMark(on)
    }

    fun showExpanded(open: Boolean) {
        markView?.rotation = if (open) 180f else 0f
        if (android.os.Build.VERSION.SDK_INT >= 30) stateDescription = UiText.text(if (open) "펼쳐짐" else "접힘")
    }

    fun usable(on: Boolean) {
        isEnabled = on
        title.alpha = ProductDisabledLook.alpha(on, ProductDisabledLook.Part.TITLE)
        detail.alpha = ProductDisabledLook.alpha(on, ProductDisabledLook.Part.REASON)
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            if (child !== words) child.alpha = ProductDisabledLook.alpha(on, ProductDisabledLook.Part.CONTROL)
        }
        if (buttonUnder) trailing?.alpha = ProductDisabledLook.alpha(on, ProductDisabledLook.Part.CONTROL)
    }

    private companion object {
        const val GAP = 14
        const val ICON_SIDE = 12
        const val STACK_DP = 270
    }
}

internal class ProductPanel(activity: Activity, private val theme: ProductTheme, private val place: ProductPlace, divided: Boolean) : LinearLayout(activity) {
    init {
        orientation = VERTICAL
        layoutParams = LayoutParams(-1, -2)
        if (place == ProductPlace.PANEL) {
            background = theme.rounded(theme.surface, 16)
            clipToOutline = true
        }
        if (divided) {
            dividerDrawable = theme.divider(place.start, place.lineEnd)
            showDividers = if (place == ProductPlace.LIST || place == ProductPlace.EDGE) SHOW_DIVIDER_MIDDLE or SHOW_DIVIDER_BEGINNING else SHOW_DIVIDER_MIDDLE
        }
    }

    fun startLines(start: Int) { dividerDrawable = theme.divider(start, place.lineEnd) }

    override fun onViewAdded(child: View) {
        super.onViewAdded(child)
        (child as? ProductRow)?.place(place)
    }
}

internal abstract class ProductRowParts(activity: Activity, theme: ProductTheme) : ProductBasicParts(activity, theme) {
    fun panel(vararg rows: View) = ProductPanel(activity, theme, ProductPlace.PANEL, divided = true).apply { rows.forEach { addView(it) } }

    fun lines(vararg rows: View) = ProductPanel(activity, theme, ProductPlace.EDGE, divided = true).apply {
        layoutParams = edge()
        rows.forEach { addView(it) }
    }

    fun edge() = LinearLayout.LayoutParams(-1, -2).apply {
        marginStart = -theme.dp(ProductTheme.GUTTER)
        marginEnd = -theme.dp(ProductTheme.GUTTER)
    }

    fun linesInside(vararg rows: View) = ProductPanel(activity, theme, ProductPlace.LIST, divided = true).apply { rows.forEach { addView(it) } }

    fun homeRows(vararg rows: View, edge: Boolean = false) =
        ProductPanel(activity, theme, if (edge) ProductPlace.HOME_EDGE else ProductPlace.HOME, divided = true).apply { rows.forEach { addView(it) } }

    fun sheetRows(vararg rows: View) = ProductPanel(activity, theme, ProductPlace.SHEET, divided = true).apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply {
            marginStart = -theme.dp(ProductPlace.SHEET.start)
            marginEnd = -theme.dp(ProductPlace.SHEET.end)
        }
        rows.forEach { addView(it) }
    }

    fun card(vararg parts: View) = ProductPanel(activity, theme, ProductPlace.PANEL, divided = false).apply {
        setPadding(theme.dp(TEXT_INSET), theme.dp(16), theme.dp(TEXT_INSET), theme.dp(16))
        parts.forEach { addView(it) }
    }

    fun box(vararg parts: View) = column().apply {
        background = theme.rounded(theme.tile, 14)
        setPadding(theme.dp(16), theme.dp(14), theme.dp(16), theme.dp(14))
        layoutParams = LinearLayout.LayoutParams(-1, -2)
        parts.forEach { addView(it) }
    }

    fun row(
        title: CharSequence,
        detail: CharSequence = "",
        trailing: View? = null,
        value: CharSequence? = null,
        mark: ProductMark? = null,
        leading: View? = null,
        danger: Boolean = false,
        action: (() -> Unit)? = null,
    ) = ProductRow(activity, this, title, detail,
        mark ?: if (action != null && trailing == null) ProductMark.PAGE else ProductMark.NONE,
        leading, trailing, danger, action).apply { if (value != null) showValue(value) }

    fun switchRow(
        title: String,
        checked: Boolean,
        detail: CharSequence = "",
        leading: View? = null,
        page: (() -> Unit)? = null,
        change: (Boolean) -> Unit,
    ) = row(title, detail, toggle(checked, title, change), leading = leading, action = page)

    fun stateRow(
        title: String,
        state: ProductState,
        trailing: View? = null,
        detail: CharSequence? = null,
        action: (() -> Unit)? = null,
    ) = row(title, detail ?: "", trailing, action = action).apply { showState(state) }

    fun leadRow(title: CharSequence, detail: CharSequence, picture: View, action: () -> Unit) =
        row(title, detail, leading = picture, action = action).apply { lead() }

    fun choiceBlock(title: String, choice: View, value: String? = null, gap: Int = 12) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        val side = theme.dp(14)
        setPadding(side, side, side, theme.dp(16))
        addView(LinearLayout(activity).apply {
            gravity = android.view.Gravity.CENTER_VERTICAL
            setPadding(theme.dp(4), 0, 0, 0)
            addView(text(title), LinearLayout.LayoutParams(0, -2, 1f))
            if (value != null) addView(text(value, ProductType.VALUE, theme.link))
        }, LinearLayout.LayoutParams(-1, -2))
        addView(choice, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(gap) })
    }

    fun choiceRow(title: String, selected: Boolean, detail: CharSequence? = null, action: () -> Unit) =
        row(title, detail ?: "", mark = if (selected) ProductMark.CHOSEN else ProductMark.NONE, action = action).apply { radio(this, selected) }

    fun foldRow(title: String, open: Boolean, value: String? = null, action: () -> Unit) =
        row(title, value = value, mark = ProductMark.FOLD, action = action).apply { showExpanded(open) }

    fun valueRow(title: String, value: CharSequence = "--") = row(title, value = value)

    fun messageRow(message: CharSequence, button: String, action: () -> Unit) = row(message, trailing = smallButton(button, action))

    fun toggle(checked: Boolean, label: String, action: (Boolean) -> Unit): CompoundButton = ProductToggle(activity, theme).apply {
        contentDescription = label
        isChecked = checked
        setOnCheckedChangeListener { _, value -> action(value) }
    }

    fun <T : View> enabled(view: T, value: Boolean): T = view.apply {
        if (this is ProductRow) usable(value) else {
            isEnabled = value
            alpha = ProductDisabledLook.alpha(value, ProductDisabledLook.Part.WHOLE)
        }
    }
}
