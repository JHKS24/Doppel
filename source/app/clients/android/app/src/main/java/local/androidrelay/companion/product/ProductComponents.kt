package local.androidrelay.companion.product

import android.app.Activity
import android.app.Dialog
import android.text.Editable
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.PopupWindow
import android.widget.ScrollView
import android.widget.Space
import android.widget.TextView
import local.androidrelay.companion.UiText

internal object ProductDraftLayout {
    fun lines(available: Int, padding: Int, lineHeight: Int, maximum: Int) =
        ((available - padding) / lineHeight).coerceIn(1, maximum)

    const val FIELD_INSET = 12

    fun lineHeight(field: EditText) = maxOf(field.lineHeight, field.layout?.getLineBottom(0) ?: 0)

    fun oneLineHeight(field: EditText) = maxOf(field.minimumHeight, lineHeight(field) + field.paddingTop + field.paddingBottom)

    fun compactSearch(available: Int, bar: Int, line: Int, inset: Int, row: Int) =
        available < bar + maxOf(row, line + 2 * inset)

    fun fit(field: EditText, available: Int, maximum: Int) {
        val count = lines(available, field.paddingTop + field.paddingBottom, lineHeight(field), maximum)
        if (field.maxLines != count) field.maxLines = count
    }

    fun scrollInside(field: EditText) {
        field.setOnTouchListener { view, event ->
            if (event.actionMasked == MotionEvent.ACTION_DOWN && (view.canScrollVertically(-1) || view.canScrollVertically(1))) {
                view.parent.requestDisallowInterceptTouchEvent(true)
            }
            false
        }
    }
}

internal class ProductComponents(activity: Activity, theme: ProductTheme = ProductTheme(activity)) : ProductSheetParts(activity, theme) {
    fun page(title: String, end: List<View> = emptyList(), field: View? = null, headed: Boolean = true, back: () -> Unit) =
        ProductPage(activity, this, title, end, field, headed, back)

    fun toast(message: String, undo: String? = null, over: Dialog? = null, run: (() -> Unit)? = null) =
        ProductToast.show(activity, over, this, message, undo, run)

    fun undoToast(message: String, gone: () -> Unit, undo: () -> Unit) =
        ProductToast.show(activity, null, this, message, UiText.text("되돌리기"), undo, gone)

    fun steps(title: String, current: Int, total: Int) = column().apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2)
        setPadding(theme.dp(8), 0, theme.dp(8), 0)
        val ahead = ProductAccent.blend(theme.background, theme.off, .6f)
        addView(LinearLayout(activity).apply {
            for (index in 1..total) addView(View(activity).apply {
                background = theme.rounded(if (index <= current) theme.accent else ahead, 2)
            }, LinearLayout.LayoutParams(0, theme.dp(4), 1f).apply { if (index > 1) marginStart = theme.dp(6) })
        })
        addView(line(UiText.format("{0}, {1}단계 중 {2}단계", title, total, current)), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(18) })
    }

    fun progress() = ProductProgress(activity, theme)

    fun check(checked: Boolean, label: String, action: (Boolean) -> Unit) = ProductCheck(activity, theme).apply {
        contentDescription = label
        isChecked = checked
        setOnCheckedChangeListener { _, value -> action(value) }
    }

    fun swatches(selected: AccentPreset, choose: (AccentPreset) -> Unit) = ProductSwatches(activity, theme, selected, choose)

    fun slider(glyph: String?, name: String) = ProductSlider(activity, this, glyph, name)

    fun photo() = ProductPhotoCell(activity, theme)

    fun tile(glyph: String, press: () -> Unit) = ProductTile(activity, this, glyph, press)

    fun symbolRows(vararg rows: View) = panel(*rows).apply { startLines(55) }

    fun rowSymbol(glyph: String, color: Int = theme.secondary, room: Int = 25) = android.widget.FrameLayout(activity).apply {
        addView(ProductGlyphView(activity, glyph, color), android.widget.FrameLayout.LayoutParams(theme.dp(23), theme.dp(23), Gravity.CENTER_VERTICAL))
        layoutParams = LinearLayout.LayoutParams(theme.dp(room), theme.dp(23))
    }

    fun cell(row: ProductRow) = ProductCell(activity, theme, row)

    fun pickRow(title: CharSequence, detail: CharSequence = "", leading: View? = null, action: () -> Unit): ProductRow {
        val mark = ProductCheck(activity, theme).apply {
            isClickable = false
            isFocusable = false
            background = null
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        return row(title, detail, mark, leading = leading, action = action).apply {
            accessibilityDelegate = object : View.AccessibilityDelegate() {
                override fun onInitializeAccessibilityNodeInfo(host: View, info: android.view.accessibility.AccessibilityNodeInfo) {
                    super.onInitializeAccessibilityNodeInfo(host, info)
                    info.className = "android.widget.CheckBox"
                    info.isCheckable = true
                    info.isChecked = host.isSelected
                }
            }
        }
    }

    fun crumbs() = ProductCrumbs(activity, this)

    fun sending(stop: () -> Unit) = ProductSending(activity, this, stop)

    fun ask(title: String, words: String, button: String, action: () -> Unit) = column().apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2)
        setPadding(theme.dp(8), theme.dp(10), theme.dp(8), theme.dp(10))
        addView(text(title, ProductType.NAME, strong = true).apply { isAccessibilityHeading = true }, LinearLayout.LayoutParams(-1, -2))
        addView(line(words), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(6) })
        addView(mainButton(button, action), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(20) })
    }

    fun ownWords(value: CharSequence) = text(value, color = theme.onAccent).apply {
        maxWidth = theme.dp(290)
        setPadding(theme.dp(16), theme.dp(11), theme.dp(16), theme.dp(11))
        val round = theme.dp(18).toFloat()
        val tail = theme.dp(5).toFloat()
        background = theme.rounded(theme.accent, 18).apply { cornerRadii = floatArrayOf(round, round, round, round, tail, tail, round, round) }
        layoutParams = LinearLayout.LayoutParams(-2, -2).apply { gravity = Gravity.END }
    }

    fun appIcon(name: String, pictured: Boolean): View {
        val size = theme.dp(APP_ICON)
        val view: View = if (pictured) ImageView(activity).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        } else text(name.trim().take(1).uppercase(), ProductType.VALUE, theme.secondary, strong = true).apply {
            gravity = Gravity.CENTER
            background = theme.rounded(theme.tile, 11)
            minimumHeight = size
            minimumWidth = size
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        view.layoutParams = LinearLayout.LayoutParams(size, size)
        return view
    }

    fun field(hintText: String): EditText = ProductInput(activity).apply {
        hint = hintText
        setSingleLine()
        styleField(this)
    }

    fun styleField(view: EditText) {
        input(view)
        view.background = theme.underline()
        view.minHeight = theme.dp(54)
        view.setPadding(0, theme.dp(12), 0, theme.dp(12))
    }

    fun composerField(): EditText = ProductInput(activity).apply {
        input(this)
        background = null
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        val inset = theme.dp(ProductDraftLayout.FIELD_INSET)
        setPadding(0, inset, 0, inset)
    }

    fun searchField(name: String, words: String, changed: (String) -> Unit): EditText = composerField().apply {
        hint = name
        contentDescription = name
        setSingleLine()
        imeOptions = EditorInfo.IME_ACTION_SEARCH or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
        setText(words)
        setSelection(text.length)
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(words: CharSequence?, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(words: CharSequence?, start: Int, before: Int, count: Int) = Unit
            override fun afterTextChanged(words: Editable?) = changed(words.toString())
        })
        setOnEditorActionListener { _, action, _ ->
            if (action == EditorInfo.IME_ACTION_SEARCH) activity.getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(windowToken, 0)
            else false
        }
    }

    private fun input(view: EditText) = with(view) {
        includeFontPadding = false
        setFallbackLineSpacing(false)
        gravity = Gravity.CENTER_VERTICAL or Gravity.START
        typeface = ProductType.face(false)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, ProductType.BODY)
        setTextColor(theme.label)
        setHintTextColor(theme.secondary)
        highlightColor = theme.withAlpha(theme.link, 70)
        textCursorDrawable = ProductCaret(theme)
    }

    fun group(vararg parts: View) = column().apply {
        background = theme.rounded(theme.surface, 18)
        clipToOutline = true
        clipToPadding = false
        parts.forEach { addView(it) }
    }

    fun controlInfo(status: TextView, detail: TextView) = column().apply {
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        setPadding(theme.dp(12), 0, theme.dp(8), 0)
        status.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        addView(status)
        addView(detail, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(3) })
    }

    fun controlBar(end: List<View>, info: View? = null, close: () -> Unit): View {
        val tight = info != null && theme.roomForControls < 360
        val actions = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(text(UiText.text("종료", "screen"), strong = true).apply {
                gravity = Gravity.CENTER
                isFocusable = true
                minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
                minimumWidth = theme.dp(ProductTheme.MIN_TARGET_DP)
                background = theme.ripple(android.graphics.Color.TRANSPARENT, 12)
                setPadding(theme.dp(8), 0, theme.dp(8), 0)
                setOnClickListener { close() }
            }, LinearLayout.LayoutParams(-2, -2))
            addView(if (info == null || tight) Space(activity) else info, LinearLayout.LayoutParams(0, -2, 1f))
            end.forEach { addView(it) }
        }
        return column().apply {
            setBackgroundColor(theme.background)
            setPadding(theme.dp(16), theme.dp(4), theme.dp(10), 0)
            addView(actions)
            if (tight) addView(info)
        }
    }

    fun floating(vararg parts: View) = ScrollView(activity).apply {
        layoutParams = FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.END)
        background = theme.rounded(theme.surface, 16)
        clipToOutline = true
        elevation = theme.dp(8).toFloat()
        isVerticalScrollBarEnabled = false
        addView(ProductPageBody(activity, theme.dp(288)).apply {
            setPadding(0, theme.dp(8), 0, theme.dp(8))
            parts.forEach { addView(it) }
        })
    }

    fun clickHalves(left: View, right: View) = column().apply {
        addView(View(activity).apply { setBackgroundColor(theme.off) }, LinearLayout.LayoutParams(-1, theme.dp(1).coerceAtLeast(1)))
        addView(LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            listOf(left, right).forEachIndexed { index, half ->
                if (index > 0) addView(View(activity).apply { setBackgroundColor(theme.off) },
                    LinearLayout.LayoutParams(theme.dp(1).coerceAtLeast(1), theme.dp(56)))
                half.isFocusable = true
                half.background = theme.ripple(android.graphics.Color.TRANSPARENT, 12)
                addView(half, LinearLayout.LayoutParams(0, theme.dp(92), 1f))
            }
        })
    }

    fun controlRow(vararg buttons: View) = LinearLayout(activity).apply {
        gravity = Gravity.CENTER_VERTICAL
        buttons.forEachIndexed { index, button ->
            addView(button, LinearLayout.LayoutParams(0, -1, 1f).apply { if (index > 0) marginStart = theme.dp(8) })
        }
    }

    fun controlButton(label: String, action: () -> Unit) = text(label, ProductType.VALUE, strong = true).apply {
        gravity = Gravity.CENTER
        isFocusable = true
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        minimumWidth = theme.dp(ProductTheme.MIN_TARGET_DP)
        setTextColor(theme.actionColors(theme.label))
        background = theme.ripple(theme.tile, BUTTON_RADIUS)
        setPadding(theme.dp(12), theme.dp(8), theme.dp(12), theme.dp(8))
        setOnClickListener { action() }
    }

    fun controlKey(name: String, label: String, action: () -> Unit) = iconButton(name, label, action = action).apply {
        background = theme.ripple(theme.tile, BUTTON_RADIUS)
    }

    fun outlinedIcon(name: String, label: String, action: () -> Unit) = iconButton(name, label, action = action).apply {
        background = theme.ripple(android.graphics.Color.TRANSPARENT, BUTTON_RADIUS, theme.off)
        layoutParams = LinearLayout.LayoutParams(theme.dp(BUTTON_HEIGHT), theme.dp(BUTTON_HEIGHT))
    }

    fun showControl(view: View, selected: Boolean, enabled: Boolean) {
        if (view.isSelected != selected && view is TextView) {
            view.setTextColor(theme.actionColors(if (selected) theme.onStrong else theme.label))
            view.background = theme.ripple(if (selected) theme.strong else theme.tile, BUTTON_RADIUS)
            view.setPadding(theme.dp(12), theme.dp(8), theme.dp(12), theme.dp(8))
        }
        view.isSelected = selected
        view.isEnabled = enabled
        if (view !is TextView) view.alpha = ProductDisabledLook.alpha(enabled, ProductDisabledLook.Part.CONTROL)
    }

    fun menu(anchor: View, vararg choices: Pair<String, () -> Unit>) {
        val popup = PopupWindow(activity)
        val items = panel()
        choices.forEach { (title, action) ->
            items.addView(row(title, mark = ProductMark.NONE, action = {
                popup.dismiss()
                action()
            }))
        }
        popup.contentView = ScrollView(activity).apply { addView(items) }
        popup.width = minOf(activity.resources.displayMetrics.widthPixels - theme.dp(32), theme.dp(260))
        popup.height = WindowManager.LayoutParams.WRAP_CONTENT
        popup.setBackgroundDrawable(theme.rounded(theme.surface, 16))
        popup.elevation = theme.dp(8).toFloat()
        popup.isOutsideTouchable = true
        popup.isFocusable = true
        popup.showAsDropDown(anchor, 0, 0, Gravity.END)
    }

    companion object { const val APP_ICON = 34 }
}
