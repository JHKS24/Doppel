package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.AccentPreset
import local.androidrelay.companion.product.MacBatteryState
import local.androidrelay.companion.product.ProductAccent
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductConnectionActions
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductGlyphView
import local.androidrelay.companion.product.ProductStatusDot
import local.androidrelay.companion.product.ProductSliderColors
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductText

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.roundToInt

internal object V4ViewTags {
    const val ENABLE_ALL = "v4.enableAll"
    const val SEND_PHOTOS = "v4-send-photos"
    const val MAC_BUTTONS = "v4-mac-buttons"
}

internal class V4Root(context: Context) : FrameLayout(context) {
    val column = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    val overlay = FrameLayout(context)

    init {
        addView(column, LayoutParams(-1, -1))
        addView(overlay, LayoutParams(-1, -1))
        overlay.isClickable = false
    }
}

internal class V4Palette(val theme: ProductTheme) {
    val page = if (theme.dark) 0xFF000000.toInt() else 0xFFF2F3F5.toInt()
    val surface = if (theme.dark) 0xFF17181B.toInt() else 0xFFFFFFFF.toInt()
    val tile = if (theme.dark) 0xFF25262A.toInt() else 0xFFF1F2F4.toInt()
    val accentSoft = ProductAccent.blend(surface, theme.accent, if (theme.dark) 0.22f else 0.13f)
    val line = if (theme.dark) 0xFF2A2E36.toInt() else 0xFFE0E3E9.toInt()
    val accentLine = ProductAccent.blend(if (theme.dark) 0xFF3A4350.toInt() else 0xFFD9E1EC.toInt(), theme.accent, 0.45f)
    val warning = if (theme.dark) 0xFFF0B75A.toInt() else 0xFF9D5A00.toInt()
    val fill = theme.accent
    val onFill = V4Colors.onFill(theme.accent, theme.dark)
}

internal class V4ConnectionBarView(
    context: Context,
    private val theme: ProductTheme,
    private val palette: V4Palette,
    onOpen: () -> Unit,
    private val onButton: (ProductConnectionActions.Action) -> Unit,
) : LinearLayout(context) {
    private val dot = ProductStatusDot(context, theme.success)
    private val name = TextView(context).apply {
        setTextColor(theme.label)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        maxLines = 1; ellipsize = TextUtils.TruncateAt.END
    }
    private val detail = TextView(context).apply {
        setTextColor(theme.secondary)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        maxLines = 1; ellipsize = TextUtils.TruncateAt.END
    }
    private val button = TextView(context).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        gravity = Gravity.CENTER
        minHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        setPadding(theme.dp(16), 0, theme.dp(16), 0)
        isClickable = true; isFocusable = true
    }
    private val manage = LinearLayout(context).apply {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        setPadding(theme.dp(8), 0, 0, 0)
        isClickable = true; isFocusable = true
        background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
        setOnClickListener { onOpen() }
        addView(TextView(context).apply {
            text = UiText.text("연결 관리")
            setTextColor(theme.accent)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            maxLines = 1
        })
        addView(ProductGlyphView(context, "chev", theme.accent), LayoutParams(theme.dp(16), theme.dp(16)))
    }
    private val battery = TextView(context).apply {
        setTextColor(theme.secondary)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        maxLines = 1
        setPadding(theme.dp(12), theme.dp(4), theme.dp(12), theme.dp(4))
        background = theme.rounded(palette.tile, 12)
        visibility = View.GONE
    }
    private var shown: ProductConnectionActions.Action? = null
    private var shownDisplay: V4CardDisplay? = null
    private var shownState: ProductConnectionActions.State? = null
    private var shownBattery: String? = null

    init {
        orientation = VERTICAL
        addView(V4TitleBadge(context, name, battery, theme.dp(8)), LayoutParams(-1, -2))
        addView(LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(dot)
            addView(detail, LayoutParams(0, -2, 1f).apply { marginStart = theme.dp(4) })
            addView(button, LayoutParams(-2, -2).apply { marginStart = theme.dp(8) })
            addView(manage)
        }, LayoutParams(-1, -2).apply { topMargin = theme.dp(4) })
        button.setOnClickListener { shown?.let(onButton) }
    }

    fun show(macName: String, state: ProductConnectionActions.State, detailText: String) {
        val next = V4CardDisplay(macName, detailText, listOf(V4ConnectionBar.button(state)))
        val changes = V4CardDisplay.changes(shownDisplay, next)
        if (!changes.any && shownState == state) return
        shownDisplay = next; shownState = state
        if (changes.name) name.text = macName
        if (changes.detail) detail.text = detailText
        dot.color = when (state) {
            ProductConnectionActions.State.CONNECTED -> theme.success
            ProductConnectionActions.State.WAITING -> theme.accent
            ProductConnectionActions.State.PAUSED -> palette.warning
            ProductConnectionActions.State.DISCONNECTED, ProductConnectionActions.State.OFF -> theme.secondary
        }
        val action = V4ConnectionBar.button(state)
        shown = action
        button.text = ProductConnectionActions.label(action)
        val quiet = action == ProductConnectionActions.Action.DISCONNECT
        button.setTextColor(if (quiet) theme.label else palette.onFill)
        button.background = if (quiet) theme.ripple(Color.TRANSPARENT, 24, stroke = theme.divider) else theme.ripple(palette.fill, 24, stroke = null)
        manage.contentDescription = UiText.format("{0}, {1}, 누르면 Mac 관리", macName, detailText)
    }

    fun showBattery(state: MacBatteryState?) {
        val text = state?.chip()
        if (text == shownBattery) return
        shownBattery = text
        battery.text = text.orEmpty()
        battery.contentDescription = state?.description()
        battery.visibility = if (text == null) View.GONE else View.VISIBLE
    }
}

internal class V4TitleBadge(context: Context, private val title: View, private val badge: View, private val gap: Int) : ViewGroup(context) {
    init {
        addView(title)
        addView(badge)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val mode = MeasureSpec.getMode(widthMeasureSpec)
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val free = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        val shows = badge.visibility != View.GONE
        if (shows) badge.measure(free, free)
        val reserved = if (shows) badge.measuredWidth + gap else 0
        title.measure(if (mode == MeasureSpec.UNSPECIFIED) free
            else MeasureSpec.makeMeasureSpec(maxOf(0, width - reserved), MeasureSpec.AT_MOST), free)
        val height = maxOf(title.measuredHeight, if (shows) badge.measuredHeight else 0)
        setMeasuredDimension(if (mode == MeasureSpec.EXACTLY) width else title.measuredWidth + reserved,
            resolveSize(height, heightMeasureSpec))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val height = bottom - top
        val rtl = layoutDirection == View.LAYOUT_DIRECTION_RTL
        val titleTop = (height - title.measuredHeight) / 2
        val titleStart = if (rtl) right - left - title.measuredWidth else 0
        title.layout(titleStart, titleTop, titleStart + title.measuredWidth, titleTop + title.measuredHeight)
        if (badge.visibility == View.GONE) return
        val badgeTop = (height - badge.measuredHeight) / 2
        val badgeStart = if (rtl) titleStart - gap - badge.measuredWidth else title.measuredWidth + gap
        badge.layout(badgeStart, badgeTop, badgeStart + badge.measuredWidth, badgeTop + badge.measuredHeight)
    }
}

internal class V4TabBar(
    context: Context,
    private val theme: ProductTheme,
    private val palette: V4Palette,
    private val onSelect: (V4Tab) -> Unit,
) : LinearLayout(context) {
    private val items = LinkedHashMap<V4Tab, Triple<View, ProductGlyphView, TextView>>()

    init {
        orientation = HORIZONTAL
        setPadding(0, theme.dp(4), 0, theme.dp(4))
        V4Tab.entries.forEach { tab ->
            val icon = ProductGlyphView(context, tab.glyph, theme.secondary)
            val pill = FrameLayout(context).apply {
                addView(icon, FrameLayout.LayoutParams(theme.dp(24), theme.dp(24), Gravity.CENTER))
            }
            val label = TextView(context).apply {
                text = UiText.text(tab.title)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                gravity = Gravity.CENTER
                includeFontPadding = false
            }
            val item = LinearLayout(context).apply {
                orientation = VERTICAL
                gravity = Gravity.CENTER
                minimumHeight = theme.dp(56)
                isClickable = true; isFocusable = true
                background = theme.ripple(Color.TRANSPARENT, 12, stroke = null)
                setOnClickListener { onSelect(tab) }
                addView(pill, LayoutParams(theme.dp(56), theme.dp(32)))
                addView(label, LayoutParams(-2, -2).apply { topMargin = theme.dp(4) })
            }
            addView(item, LayoutParams(0, -2, 1f))
            items[tab] = Triple(pill, icon, label)
        }
    }

    fun select(tab: V4Tab) {
        items.forEach { (each, parts) ->
            val on = each == tab
            parts.first.background = if (on) theme.rounded(palette.accentSoft, 16) else null
            parts.second.color = if (on) theme.accent else theme.secondary
            parts.third.setTextColor(if (on) theme.accent else theme.secondary)
            parts.third.typeface = Typeface.create(if (on) "sans-serif-medium" else "sans-serif", Typeface.NORMAL)
            val title = parts.third.text.toString()
            (parts.first.parent as View).contentDescription = if (on) title + ", " + UiText.text("현재 화면") else title
        }
    }
}

internal class V4Snackbar(private val host: FrameLayout, private val theme: ProductTheme) {
    private val handler = Handler(Looper.getMainLooper())
    private var view: View? = null
    private val hideRunnable = Runnable { hide() }
    var bottomOffset: () -> Int = { 0 }

    fun show(message: String, actionLabel: String? = null, onAction: (() -> Unit)? = null) {
        hide()
        val surface = if (theme.dark) 0xFFE8EAF0.toInt() else 0xFF2A2F3A.toInt()
        val ink = if (theme.dark) 0xFF171B22.toInt() else 0xFFF5F7FA.toInt()
        val action = ProductAccent.blend(theme.accent, ink, 0.35f)
        val bar = LinearLayout(host.context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = theme.dp(48)
            setPadding(theme.dp(16), theme.dp(8), theme.dp(8), theme.dp(8))
            background = theme.rounded(surface, 12)
            elevation = theme.dp(6).toFloat()
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            addView(ProductText.phraseBreaks(TextView(context).apply {
                text = message
                setTextColor(ink)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                maxLines = 3
            }), LinearLayout.LayoutParams(0, -2, 1f))
            if (actionLabel != null && onAction != null) {
                addView(TextView(context).apply {
                    text = actionLabel
                    setTextColor(action)
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                    typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
                    gravity = Gravity.CENTER
                    minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
                    minimumWidth = theme.dp(ProductTheme.MIN_TARGET_DP)
                    setPadding(theme.dp(12), 0, theme.dp(12), 0)
                    isClickable = true; isFocusable = true
                    setOnClickListener { hide(); onAction() }
                })
            }
        }
        view = bar
        host.addView(bar, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM).apply {
            setMargins(theme.dp(12), 0, theme.dp(12), theme.dp(12) + bottomOffset())
        })
        bar.announceForAccessibility(message)
        handler.postDelayed(hideRunnable, if (actionLabel != null && onAction != null) 6_000L else 3_500L)
    }

    fun hide() {
        handler.removeCallbacks(hideRunnable)
        view?.let { host.removeView(it) }
        view = null
    }
}

internal object V4Sheet {
    fun show(activity: Activity, ui: ProductComponents, title: String, content: View, input: Boolean = false,
        onDismiss: (() -> Unit)? = null): Dialog {
        val theme = ui.theme
        val dialog = Dialog(activity)
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val surface = if (theme.dark) 0xFF171B22.toInt() else 0xFFF3F4F6.toInt()
        val radius = theme.dp(24).toFloat()
        val maxBody = (activity.resources.displayMetrics.heightPixels * .80f).toInt()
        val sheet = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(theme.dp(16), theme.dp(8), theme.dp(16), theme.dp(16))
            background = GradientDrawable().apply {
                setColor(surface)
                cornerRadii = floatArrayOf(radius, radius, radius, radius, 0f, 0f, 0f, 0f)
            }
            addView(View(activity).apply { background = theme.rounded(theme.withAlpha(theme.label, 40), 2) },
                LinearLayout.LayoutParams(theme.dp(36), theme.dp(4)).apply { gravity = Gravity.CENTER_HORIZONTAL; bottomMargin = theme.dp(12) })
            addView(LinearLayout(activity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                addView(ui.heading(title), LinearLayout.LayoutParams(0, -2, 1f))
                addView(ui.action(UiText.text("닫기"), ProductDialogAction.Role.SECONDARY) { dialog.dismiss() })
            }, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(8) })
            addView(object : ScrollView(activity) {
                override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                    super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(maxBody, MeasureSpec.AT_MOST))
                }
            }.apply {
                isVerticalScrollBarEnabled = false
                addView(content)
            }, LinearLayout.LayoutParams(-1, -2))
        }
        dialog.setContentView(sheet)
        dialog.setOnDismissListener { onDismiss?.invoke() }
        return present(dialog, input)
    }

    fun panel(activity: Activity, theme: ProductTheme, surface: Int, content: View, topGapDp: Int = 48,
        onDismiss: (() -> Unit)? = null): Dialog {
        val dialog = Dialog(activity)
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val card = FrameLayout(activity).apply {
            background = GradientDrawable().apply { setColor(surface); cornerRadius = theme.dp(24).toFloat() }
            clipToOutline = true
            addView(content, FrameLayout.LayoutParams(-1, -2))
        }
        val root = object : FrameLayout(activity) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val limit = activity.resources.displayMetrics.heightPixels - theme.dp(topGapDp)
                val given = MeasureSpec.getSize(heightMeasureSpec)
                val height = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) limit else minOf(given, limit)
                super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(height, MeasureSpec.AT_MOST))
            }
        }.apply {
            setPadding(theme.dp(16), 0, theme.dp(16), theme.dp(16))
            addView(card, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM))
        }
        dialog.setContentView(root)
        dialog.setOnDismissListener { onDismiss?.invoke() }
        return present(dialog, input = false)
    }

    private fun present(dialog: Dialog, input: Boolean): Dialog {
        dialog.window?.apply {
            setBackgroundDrawable(android.graphics.drawable.ColorDrawable(Color.TRANSPARENT))
            addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            setDimAmount(.36f)
            setGravity(Gravity.BOTTOM)
            setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT)
            @Suppress("DEPRECATION")
            setSoftInputMode(ProductDialogAction.softInputMode(input))
        }
        dialog.show()
        dialog.window?.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT)
        return dialog
    }
}

internal class V4AccentSwatches(
    context: Context,
    private val theme: ProductTheme,
    selected: AccentPreset,
    onChoose: (AccentPreset) -> Unit,
) : LinearLayout(context) {
    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        val rows = AccentPreset.entries.chunked(4)
        orientation = VERTICAL
        rows.forEach { chunk ->
            addView(LinearLayout(context).apply {
                orientation = HORIZONTAL
                chunk.forEach { preset ->
                    val on = preset == selected
                    addView(FrameLayout(context).apply {
                        isClickable = true; isFocusable = true
                        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
                        contentDescription = UiText.text(preset.label) + if (on) ", " + UiText.text("선택됨") else ""
                        background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
                        setOnClickListener { if (!on) onChoose(preset) }
                        addView(View(context).apply {
                            background = GradientDrawable().apply {
                                shape = GradientDrawable.OVAL
                                setColor(preset.color(theme.dark))
                                if (on) setStroke(theme.dp(3), theme.label)
                            }
                        }, FrameLayout.LayoutParams(theme.dp(32), theme.dp(32), Gravity.CENTER))
                    }, LayoutParams(0, theme.dp(ProductTheme.MIN_TARGET_DP), 1f))
                }
            }, LayoutParams(-1, -2))
        }
    }
}


internal class V4Slider(
    context: Context,
    private val theme: ProductTheme,
    glyph: String,
    private val name: String,
) : LinearLayout(context) {
    private val seek = android.widget.SeekBar(context).apply {
        max = 100
        ProductSliderColors.apply(this, theme)
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
    }
    private val value = TextView(context).apply {
        setTextColor(theme.secondary)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        gravity = Gravity.END or Gravity.CENTER_VERTICAL
        maxLines = 1
        minWidth = theme.dp(44)
    }
    private val unavailableText = TextView(context).apply {
        setTextColor(theme.secondary)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        gravity = Gravity.START or Gravity.CENTER_VERTICAL
        maxLines = 2
        visibility = GONE
    }
    private var touching = false
    var onStart: () -> Unit = {}
    var onChange: (value: Double, finished: Boolean) -> Unit = { _, _ -> }

    init {
        orientation = HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        addView(ProductGlyphView(context, glyph, theme.secondary), LayoutParams(theme.dp(24), theme.dp(24)))
        addView(seek, LayoutParams(0, theme.dp(ProductTheme.MIN_TARGET_DP), 1f).apply { marginStart = theme.dp(4) })
        addView(unavailableText, LayoutParams(0, -2, 1f).apply { marginStart = theme.dp(12) })
        addView(value, LayoutParams(-2, -2))
        seek.setOnSeekBarChangeListener(object : android.widget.SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(bar: android.widget.SeekBar, progress: Int, fromUser: Boolean) {
                if (!fromUser) return
                value.text = "$progress%"
                onChange(progress / 100.0, false)
            }
            override fun onStartTrackingTouch(bar: android.widget.SeekBar) { touching = true; onStart() }
            override fun onStopTrackingTouch(bar: android.widget.SeekBar) { touching = false; onChange(bar.progress / 100.0, true) }
        })
    }

    fun show(level: Double?, ready: Boolean, reason: String?, unavailable: String? = null) {
        val cannot = unavailable != null && level == null
        val seekShown = if (cannot) GONE else VISIBLE
        if (seek.visibility != seekShown) seek.visibility = seekShown
        val wordsShown = if (cannot) VISIBLE else GONE
        if (unavailableText.visibility != wordsShown) unavailableText.visibility = wordsShown
        if (cannot && unavailableText.text.toString() != unavailable) unavailableText.text = unavailable
        val valueShown = if (cannot) GONE else VISIBLE
        if (value.visibility != valueShown) value.visibility = valueShown
        if (cannot) { contentDescription = "$name, $unavailable"; return }
        if (!touching && level != null) {
            val progress = (level * 100).roundToInt().coerceIn(0, 100)
            if (seek.progress != progress) seek.progress = progress
        }
        val text = level?.let { "${(it * 100).roundToInt().coerceIn(0, 100)}%" } ?: "--"
        if (!touching && value.text.toString() != text) value.text = text
        seek.isEnabled = ready
        contentDescription = name + ", " + (if (ready) text else reason ?: UiText.text("확인 중"))
    }
}
