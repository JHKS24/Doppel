package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.Window
import android.view.WindowManager
import android.widget.CompoundButton
import android.widget.LinearLayout
import android.widget.Space
import android.widget.TextView
import android.widget.ScrollView

internal const val VALUE_SHARE = 0.4f

internal class ProductComponents(
    private val activity: Activity,
    val theme: ProductTheme,
) {
    fun column(screen: Boolean = false) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        if (screen) background = theme.screen()
    }

    fun header(title: String) = TextView(activity).apply {
        text = title
        setTextColor(theme.label)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 22f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        gravity = Gravity.CENTER_VERTICAL
        setPadding(theme.dp(theme.gutter), theme.dp(12), theme.dp(theme.gutter), theme.dp(8))
        minimumHeight = theme.dp(52)
        layoutParams = LinearLayout.LayoutParams(-1, -2)
    }

    fun body(value: String, color: Int = theme.label) = label(value, 15f, color)
    fun heading(value: String) = label(value, 20f, theme.label).apply {
        typeface = Typeface.create("sans-serif", Typeface.NORMAL)
    }
    fun caption(value: String) = label(value, 13f, theme.secondary).apply { setLineSpacing(0f, 1.14f) }

    fun action(title: String, role: ProductDialogAction.Role = ProductDialogAction.Role.PRIMARY, action: () -> Unit) = TextView(activity).apply {
        text = title
        gravity = Gravity.CENTER
        setTextColor(theme.actionColors(roleColor(role)))
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        isAllCaps = false
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        minimumWidth = theme.dp(ProductTheme.MIN_TARGET_DP)
        setPadding(theme.dp(14), theme.dp(10), theme.dp(14), theme.dp(10))
        ProductText.phraseBreaks(this)
        background = theme.ripple(theme.withAlpha(theme.label, if (theme.dark) 16 else 9), 8, stroke = null)
        isClickable = true
        isFocusable = true
        setOnClickListener { action() }
    }

    fun section() = column().apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(18) }
    }

    var workspace = false

    val designSurface get() = if (theme.dark) 0xFF1B2028.toInt() else 0xFFFFFFFF.toInt()

    fun settingsGroup() = column().apply {
        if (workspace) {
            setPadding(theme.dp(4), theme.dp(2), theme.dp(4), theme.dp(2))
            background = theme.rounded(designSurface, 12)
        } else {
            setPadding(theme.dp(12), theme.dp(2), theme.dp(12), theme.dp(2))
            background = theme.rounded(theme.glass, 14).apply {
                setStroke(1, theme.withAlpha(theme.label, 22))
            }
        }
        clipToOutline = true
    }

    fun groupDivider() = View(activity).apply {
        setBackgroundColor(theme.withAlpha(theme.label, 22))
        layoutParams = LinearLayout.LayoutParams(-1, 1)
    }

    fun sectionCaption(value: String) = caption(value).apply {
        if (workspace) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setPadding(theme.dp(if (workspace) 4 else 8), 0, 0, 0)
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply {
            topMargin = theme.dp(20); bottomMargin = theme.dp(8)
        }
    }

    fun statusPill() = TextView(activity).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
        typeface = Typeface.create("sans-serif", Typeface.BOLD)
        setPadding(theme.dp(12), theme.dp(7), theme.dp(12), theme.dp(7))
        gravity = Gravity.CENTER_VERTICAL
        minHeight = theme.dp(32)
        background = theme.rounded(theme.accentSoft, 16)
        layoutParams = LinearLayout.LayoutParams(-2, -2)
    }

    fun toggle(checked: Boolean, label: String, action: (Boolean) -> Unit): CompoundButton =
        ProductToggle(activity, theme).apply {
            contentDescription = label
            isChecked = checked
            setOnCheckedChangeListener { _, value -> action(value) }
        }

    fun chevron(back: Boolean = false, color: Int = theme.secondary): View =
        ProductChevron(activity, theme, back, color)

    fun settingsRow(
        kind: String,
        title: String,
        subtitle: String,
        trailing: View? = null,
        action: (() -> Unit)? = null,
        value: String? = null,
        danger: Boolean = false,
    ) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        val outline = workspace
        minimumHeight = theme.dp(if (outline) (if (subtitle.isBlank()) 56 else 64) else (if (subtitle.isBlank()) 54 else 64))
        setPadding(if (outline) theme.dp(12) else 0, theme.dp(8), if (outline) theme.dp(8) else 0, theme.dp(8))
        if (action != null) {
            isClickable = true
            isFocusable = true
            background = theme.ripple(android.graphics.Color.TRANSPARENT, 16, stroke = null)
            setOnClickListener { action() }
        }
        if (outline) {
            addView(ProductFeatureIcon(activity, theme, kind, plain = true),
                LinearLayout.LayoutParams(theme.dp(24), theme.dp(24)).apply { rightMargin = theme.dp(12) })
        } else {
            addView(ProductFeatureIcon(activity, theme, kind),
                LinearLayout.LayoutParams(theme.dp(32), theme.dp(32)).apply { rightMargin = theme.dp(13) })
        }
        addView(column().apply {
            addView(body(title, if (danger) theme.danger else theme.label))
            if (subtitle.isNotBlank()) {
                addView(caption(subtitle), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(4) })
            }
        }, LinearLayout.LayoutParams(0, -2, 1f))
        if (value != null) addView(body(value, theme.secondary).apply {
            gravity = Gravity.END; maxLines = 1; ellipsize = android.text.TextUtils.TruncateAt.END
            maxWidth = (activity.resources.displayMetrics.widthPixels * VALUE_SHARE).toInt()
        }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = theme.dp(8) })
        when {
            trailing is ProductToggle -> addView(trailing, LinearLayout.LayoutParams(-2, -2))
            trailing != null -> addView(trailing, LinearLayout.LayoutParams(theme.dp(54), theme.dp(34)))
            action != null -> addView(chevron(),
                LinearLayout.LayoutParams(theme.dp(28), theme.dp(30)))
        }
    }

    fun rowTitle(row: View): TextView? =
        ((row as? LinearLayout)?.getChildAt(1) as? LinearLayout)?.getChildAt(0) as? TextView

    fun rowSubtitle(row: View): TextView? =
        ((row as? LinearLayout)?.getChildAt(1) as? LinearLayout)?.getChildAt(1) as? TextView

    fun valueRow(title: String, value: String = "--"): Pair<View, TextView> {
        val valueView = body(value, theme.secondary).apply { gravity = Gravity.END }
        val row = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = theme.dp(48)
            setPadding(0, theme.dp(8), 0, theme.dp(8))
            addView(body(title), LinearLayout.LayoutParams(0, -2, 1f))
            addView(valueView, LinearLayout.LayoutParams(-2, -2).apply { marginStart = theme.dp(12) })
        }
        return row to valueView
    }

    fun group(title: String?, vararg rows: View): LinearLayout = column().apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2)
        if (title != null) addView(sectionCaption(title))
        addView(settingsGroup().apply {
            rows.forEachIndexed { index, row ->
                if (index > 0) addView(groupDivider())
                addView(row)
            }
        })
    }

    fun workspaceCaption(value: String) = caption(value).apply {
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        setPadding(theme.dp(4), 0, 0, 0)
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(20); bottomMargin = theme.dp(8) }
    }

    fun workspaceGroup() = column().apply {
        background = theme.rounded(designSurface, 12)
        clipToOutline = true
    }

    fun stepProgress(current: Int, total: Int, label: String): LinearLayout = column().apply {
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(12) }
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            for (index in 1..total) {
                addView(View(activity).apply {
                    background = theme.rounded(if (index <= current) theme.accent else theme.withAlpha(theme.label, 30), 2)
                }, LinearLayout.LayoutParams(0, theme.dp(4), 1f).apply { if (index > 1) marginStart = theme.dp(4) })
            }
        })
        addView(caption(label), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
    }

    fun detailAction(title: String, action: () -> Unit) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        setPadding(theme.dp(45), theme.dp(8), 0, theme.dp(8))
        isClickable = true
        isFocusable = true
        background = theme.ripple(android.graphics.Color.TRANSPARENT, 8, stroke = null)
        addView(body(title, theme.accent), LinearLayout.LayoutParams(0, -2, 1f))
        addView(chevron(), LinearLayout.LayoutParams(theme.dp(28), theme.dp(28)))
        setOnClickListener { action() }
    }

    fun space(height: Int) = Space(activity).apply {
        layoutParams = LinearLayout.LayoutParams(1, theme.dp(height))
    }

    fun actionRow(vararg views: View): LinearLayout = ProductActionRow(activity, theme.dp(8)).apply {
        views.forEach { addView(it) }
    }

    fun help(title: String, body: String) {
        dialog(title, body(body).apply { setLineSpacing(0f, 1.3f) })
    }

    private fun roleColor(role: ProductDialogAction.Role) = when (role) {
        ProductDialogAction.Role.PRIMARY -> theme.accent
        ProductDialogAction.Role.SECONDARY -> theme.label
        ProductDialogAction.Role.DANGER -> theme.danger
    }

    fun message(title: String, message: String, actions: List<ProductDialogAction>, onCancel: (() -> Unit)? = null): Dialog =
        dialog(title, body(message).apply { setLineSpacing(0f, 1.3f) }, actions = actions, onCancel = onCancel)

    fun field(hintText: String) = android.widget.EditText(activity).apply {
        hint = hintText
        setSingleLine()
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        styleProductField(this, theme)
    }

    fun fieldError() = caption("").apply {
        setTextColor(theme.danger)
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }

    fun choiceRow(title: String, action: () -> Unit) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(ProductTheme.MIN_TARGET_DP)
        setPadding(theme.dp(8), theme.dp(8), 0, theme.dp(8))
        isClickable = true
        isFocusable = true
        contentDescription = title
        background = theme.ripple(android.graphics.Color.TRANSPARENT, 10, stroke = null)
        addView(body(title), LinearLayout.LayoutParams(0, -2, 1f))
        addView(chevron(), LinearLayout.LayoutParams(theme.dp(28), theme.dp(28)))
        setOnClickListener { action() }
    }

    fun dialog(
        title: String,
        content: View,
        fixedContentHeightDp: Int? = null,
        actions: List<ProductDialogAction> = emptyList(),
        onCancel: (() -> Unit)? = null,
        input: Boolean = false,
    ): Dialog {
        val dialog = Dialog(activity)
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val buttons = actions.ifEmpty { listOf(ProductDialogAction(UiText.text("닫기"), ProductDialogAction.Role.SECONDARY)) }
        val width = minOf(activity.resources.displayMetrics.widthPixels - theme.dp(32), theme.dp(480))
        val contentWidth = width - theme.dp(40)
        content.measure(View.MeasureSpec.makeMeasureSpec(contentWidth, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
        val maxContentHeight = (activity.resources.displayMetrics.heightPixels * .78f).toInt() - theme.dp(132)
        val root = column().apply {
            setPadding(theme.dp(20), theme.dp(20), theme.dp(20), theme.dp(16))
            background = theme.rounded(if (theme.dark) 0xFF25262A.toInt() else 0xFFF8F8FA.toInt(), 20).apply {
                setStroke(1, theme.withAlpha(theme.label, 24))
            }
            addView(heading(title), LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(16) })
            addView(ScrollView(activity).apply {
                isVerticalScrollBarEnabled = false
                addView(content)
            }, LinearLayout.LayoutParams(-1,
                (fixedContentHeightDp?.let { theme.dp(it) } ?: content.measuredHeight)
                    .coerceAtMost(maxContentHeight.coerceAtLeast(theme.dp(80)))))
            val row = actionRow(*buttons.map { choice ->
                action(choice.title, choice.role) {
                    if (!choice.keepOpen) dialog.dismiss()
                    choice.run(dialog)
                }.apply {
                    background = theme.ripple(theme.withAlpha(theme.label, if (theme.dark) 16 else 9), 9, stroke = null)
                    setPadding(theme.dp(12), theme.dp(10), theme.dp(12), theme.dp(10))
                }
            }.toTypedArray())
            addView(row, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(16) })
        }
        dialog.setContentView(root)
        if (onCancel != null) dialog.setOnCancelListener { onCancel() }
        dialog.window?.apply {
            setBackgroundDrawable(android.graphics.drawable.ColorDrawable(android.graphics.Color.TRANSPARENT))
            addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            setDimAmount(.32f)
            setLayout(width, WindowManager.LayoutParams.WRAP_CONTENT)
            @Suppress("DEPRECATION")
            setSoftInputMode(ProductDialogAction.softInputMode(input))
        }
        dialog.show()
        dialog.window?.setLayout(width, WindowManager.LayoutParams.WRAP_CONTENT)
        return dialog
    }

    fun <T : View> enabled(view: T, value: Boolean): T = view.apply {
        isEnabled = value
        val reason = rowSubtitle(this)
        val row = this as? LinearLayout
        if (reason == null || row == null) { alpha = ProductDisabledLook.alpha(value, ProductDisabledLook.Part.WHOLE); return@apply }
        alpha = 1f
        for (i in 0 until row.childCount) {
            val child = row.getChildAt(i)
            val texts = child as? LinearLayout
            if (i == 1 && texts != null && texts.childCount > 0 && texts.getChildAt(0) is TextView) {
                for (j in 0 until texts.childCount) {
                    val line = texts.getChildAt(j)
                    line.alpha = ProductDisabledLook.alpha(value, if (line === reason) ProductDisabledLook.Part.REASON else ProductDisabledLook.Part.TITLE)
                }
            } else child.alpha = ProductDisabledLook.alpha(value, ProductDisabledLook.Part.CONTROL)
        }
    }

    private fun label(value: String, size: Float, color: Int) = TextView(activity).apply {
        text = value
        setTextColor(color)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
        typeface = Typeface.create("sans-serif", Typeface.NORMAL)
        includeFontPadding = false
        ProductText.phraseBreaks(this)
    }
}

internal object ProductSwitchLook {
    data class Look(val track: Int, val border: Int, val thumb: Int, val outlined: Boolean)

    fun of(dark: Boolean, checked: Boolean, enabled: Boolean, accent: Int, secondary: Int, onAccent: Int): Look {
        fun alpha(color: Int, value: Int) = (color and 0x00FFFFFF) or (value shl 24)
        if (dark) return Look(
            track = when { !enabled -> alpha(secondary, 55); checked -> accent; else -> alpha(secondary, 75) },
            border = alpha(android.graphics.Color.WHITE, if (checked) 135 else 190),
            thumb = if (checked) onAccent else android.graphics.Color.WHITE, outlined = false)
        val fade = if (enabled) 255 else 150
        return if (checked) Look(alpha(accent, fade), alpha(accent, fade), alpha(onAccent, fade), outlined = true)
        else Look(alpha(secondary, if (enabled) 40 else 28), alpha(secondary, fade), alpha(secondary, fade), outlined = true)
    }
}

internal object ProductDisabledLook {
    enum class Part { WHOLE, CONTROL, TITLE, REASON }
    fun alpha(enabled: Boolean, part: Part): Float = if (enabled) 1f else when (part) {
        Part.WHOLE, Part.CONTROL -> .42f
        Part.TITLE -> .72f
        Part.REASON -> 1f
    }
}

internal class ProductDialogAction(
    val title: String,
    val role: Role = Role.SECONDARY,
    val keepOpen: Boolean = false,
    val run: (Dialog) -> Unit = {},
) {
    enum class Role { PRIMARY, SECONDARY, DANGER }

    companion object {
        @Suppress("DEPRECATION")
        fun softInputMode(input: Boolean) =
            if (input) WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE
            else WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
    }
}

private class ProductChevron(
    context: Context,
    private val theme: ProductTheme,
    private val back: Boolean,
    private val color: Int,
) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    override fun onDraw(canvas: Canvas) {
        paint.color = color
        val size = resources.displayMetrics.density * if (back) 24f else 20f
        canvas.save()
        canvas.translate((width - size) / 2f, (height - size) / 2f)
        ProductGlyphs.draw(canvas, ProductGlyphs.pathFor(if (back) "back" else "chev"), paint, size, size)
        canvas.restore()
    }
}

private class ProductActionRow(context: Context, private val gap: Int) : LinearLayout(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val children = (0 until childCount).map(::getChildAt).filter { it.visibility != GONE }
        val unspecified = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        val naturalWidth = children.sumOf { child ->
            child.measure(unspecified, unspecified)
            child.measuredWidth
        } + gap * (children.size - 1).coerceAtLeast(0)
        val available = MeasureSpec.getSize(widthMeasureSpec) - paddingLeft - paddingRight
        val stacked = MeasureSpec.getMode(widthMeasureSpec) != MeasureSpec.UNSPECIFIED && naturalWidth > available
        orientation = if (stacked) VERTICAL else HORIZONTAL
        children.forEachIndexed { index, child ->
            child.layoutParams = LayoutParams(if (stacked) -1 else 0, -2, if (stacked) 0f else 1f).apply {
                if (index > 0) {
                    if (stacked) topMargin = gap else marginStart = gap
                }
            }
        }
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }
}

internal object ProductToggleGeometry {
    const val TRACK_WIDTH = 51
    const val TRACK_HEIGHT = 31
    const val RING_GAP = 2
    val width = TRACK_WIDTH + RING_GAP * 2
    val height = maxOf(ProductTheme.MIN_TARGET_DP, TRACK_HEIGHT + RING_GAP * 2)
}

private class ProductToggle(context: Context, private val theme: ProductTheme) : CompoundButton(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val track = RectF()

    init {
        buttonDrawable = null
        background = null
        minimumWidth = theme.dp(ProductToggleGeometry.width)
        minimumHeight = theme.dp(ProductToggleGeometry.height)
        isClickable = true
        isFocusable = true
        defaultFocusHighlightEnabled = false
        setLayerType(LAYER_TYPE_SOFTWARE, null)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension(theme.dp(ProductToggleGeometry.width), theme.dp(ProductToggleGeometry.height))
    }

    override fun onDraw(canvas: Canvas) {
        val inset = theme.dp(1).toFloat()
        val trackW = theme.dp(ProductToggleGeometry.TRACK_WIDTH).toFloat()
        val trackH = theme.dp(ProductToggleGeometry.TRACK_HEIGHT).toFloat()
        val left = (width - trackW) / 2f
        val top = (height - trackH) / 2f
        if (isFocused) {
            val gap = theme.dp(ProductToggleGeometry.RING_GAP).toFloat()
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = gap
            paint.color = theme.focus
            track.set(left - gap / 2f, top - gap / 2f, left + trackW + gap / 2f, top + trackH + gap / 2f)
            canvas.drawRoundRect(track, track.height() / 2f, track.height() / 2f, paint)
        }
        canvas.save()
        canvas.translate(left, top)
        drawSwitch(canvas, trackW, trackH, inset)
        canvas.restore()
    }

    private fun drawSwitch(canvas: Canvas, width: Float, height: Float, inset: Float) {
        track.set(inset, inset, width - inset, height - inset)
        paint.style = Paint.Style.FILL
        val look = ProductSwitchLook.of(theme.dark, isChecked, isEnabled, theme.accent, theme.secondary, theme.onAccent)
        paint.color = look.track
        canvas.drawRoundRect(track, height / 2f, height / 2f, paint)
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = if (look.outlined) theme.dp(3) / 2f else inset
        paint.color = look.border
        canvas.drawRoundRect(track, height / 2f, height / 2f, paint)
        paint.style = Paint.Style.FILL
        paint.setShadowLayer(theme.dp(2).toFloat(), 0f, theme.dp(1).toFloat(), 0x33000000)
        paint.color = look.thumb
        val radius = theme.dp(12).toFloat()
        val center = if (isChecked) width - theme.dp(15).toFloat() else theme.dp(15).toFloat()
        canvas.drawCircle(center, height / 2f, radius, paint)
        paint.clearShadowLayer()
    }

    override fun drawableStateChanged() { super.drawableStateChanged(); invalidate() }
    override fun getAccessibilityClassName() = "android.widget.Switch"
}

internal class ProductDeviceIcon(
    context: Context,
    private val theme: ProductTheme,
    private val computer: Boolean,
    private val color: Int,
) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
    }

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    override fun onDraw(canvas: Canvas) {
        val scale = minOf(width, height) / 24f
        canvas.save()
        canvas.translate((width - 24f * scale) / 2f, (height - 24f * scale) / 2f)
        canvas.scale(scale, scale)
        paint.color = color
        paint.strokeWidth = 1.75f
        canvas.drawPath(ProductGlyphs.pathFor(if (computer) "computer" else "phone"), paint)
        canvas.restore()
    }
}

internal class ProductFeatureIcon(
    context: Context,
    private val theme: ProductTheme,
    private val kind: String,
    private val plain: Boolean = false,
) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val path = Path()

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat(); val h = height.toFloat(); val r = theme.dp(8).toFloat()
        if (plain) {
            paint.color = theme.secondary
            ProductGlyphs.draw(canvas, ProductGlyphs.pathFor(kind), paint, w, h)
            return
        }
        paint.style = Paint.Style.FILL; paint.color = tileColor()
        canvas.drawRoundRect(0f, 0f, w, h, r, r, paint)
        paint.style = Paint.Style.STROKE; paint.strokeWidth = theme.dp(1).coerceAtLeast(1) * 1.6f
        paint.color = android.graphics.Color.WHITE
        if (kind == "calls") {
            canvas.save()
            canvas.scale(.68f, .68f, w / 2f, h / 2f)
            ProductGlyphs.draw(canvas, ProductGlyphs.pathFor("phone"), paint, w, h)
            canvas.restore()
            return
        }
        val l=w*.25f; val t=h*.25f; val rr=w*.75f; val b=h*.75f
        path.reset()
        when (kind) {
            "notifications" -> {
                path.moveTo(w*.34f,h*.62f);path.quadTo(w*.32f,h*.35f,w*.5f,h*.3f)
                path.quadTo(w*.68f,h*.35f,w*.66f,h*.62f);path.lineTo(w*.72f,h*.69f);path.lineTo(w*.28f,h*.69f);path.close()
                canvas.drawPath(path,paint);canvas.drawCircle(w*.5f,h*.76f,w*.035f,paint)
            }
            "messages", "clipboard" -> {
                canvas.drawRoundRect(l,t,rr,b,h*.12f,h*.12f,paint)
                if(kind=="messages"){path.moveTo(w*.38f,b);path.lineTo(w*.31f,h*.83f);path.lineTo(w*.49f,b);canvas.drawPath(path,paint)}
                else {canvas.drawLine(w*.4f,h*.2f,w*.6f,h*.2f,paint);canvas.drawLine(w*.4f,h*.42f,w*.6f,h*.42f,paint)}
            }
            "photos" -> { canvas.drawRoundRect(l,t,rr,b,h*.08f,h*.08f,paint);canvas.drawCircle(w*.61f,h*.39f,w*.055f,paint);path.moveTo(l,h*.68f);path.lineTo(w*.42f,h*.5f);path.lineTo(w*.58f,h*.65f);path.lineTo(w*.69f,h*.56f);path.lineTo(rr,h*.68f);canvas.drawPath(path,paint) }
            "files" -> { path.moveTo(l,h*.38f);path.lineTo(w*.43f,h*.38f);path.lineTo(w*.5f,h*.3f);path.lineTo(rr,h*.3f);path.lineTo(rr,b);path.lineTo(l,b);path.close();canvas.drawPath(path,paint) }
            "screen" -> { canvas.drawRoundRect(l,t,rr,h*.68f,h*.06f,h*.06f,paint);canvas.drawLine(w*.5f,h*.68f,w*.5f,h*.78f,paint);canvas.drawLine(w*.4f,h*.78f,w*.6f,h*.78f,paint) }
            "accessibility" -> {
                canvas.drawCircle(w*.5f,h*.27f,w*.06f,paint)
                canvas.drawLine(w*.28f,h*.42f,w*.72f,h*.42f,paint)
                path.moveTo(w*.5f,h*.42f);path.lineTo(w*.5f,h*.57f)
                path.lineTo(w*.36f,h*.77f);path.moveTo(w*.5f,h*.57f);path.lineTo(w*.64f,h*.77f)
                canvas.drawPath(path,paint)
            }
            "swipeUp" -> {
                path.moveTo(w*.5f,h*.65f);path.lineTo(w*.5f,h*.23f)
                path.moveTo(w*.32f,h*.41f);path.lineTo(w*.5f,h*.23f);path.lineTo(w*.68f,h*.41f)
                canvas.drawPath(path,paint)
                canvas.drawLine(w*.31f,h*.78f,w*.69f,h*.78f,paint)
            }
            "copy" -> {
                canvas.drawRoundRect(w*.36f,h*.32f,w*.75f,h*.77f,h*.06f,h*.06f,paint)
                path.moveTo(w*.58f,h*.23f);path.lineTo(w*.28f,h*.23f)
                path.quadTo(w*.23f,h*.23f,w*.23f,h*.28f);path.lineTo(w*.23f,h*.62f)
                canvas.drawPath(path,paint)
            }
            "permissions" -> {
                canvas.drawRoundRect(w*.29f,h*.44f,w*.71f,h*.77f,h*.05f,h*.05f,paint)
                path.moveTo(w*.36f,h*.44f);path.lineTo(w*.36f,h*.34f)
                path.cubicTo(w*.36f,h*.16f,w*.64f,h*.16f,w*.64f,h*.34f)
                path.lineTo(w*.64f,h*.44f);canvas.drawPath(path,paint)
                canvas.drawLine(w*.5f,h*.57f,w*.5f,h*.64f,paint)
            }
            "diagnostics" -> {
                canvas.drawCircle(w*.5f,h*.5f,w*.28f,paint)
                canvas.drawPoint(w*.5f,h*.36f,paint)
                canvas.drawLine(w*.5f,h*.48f,w*.5f,h*.65f,paint)
            }
            "power" -> {
                canvas.drawArc(w*.24f,h*.24f,w*.76f,h*.78f,-50f,280f,false,paint)
                canvas.drawLine(w*.5f,h*.2f,w*.5f,h*.5f,paint)
            }
            "mobile" -> {
                canvas.drawPoint(w*.5f,h*.76f,paint)
                canvas.drawArc(w*.36f,h*.49f,w*.64f,h*.78f,215f,110f,false,paint)
                canvas.drawArc(w*.22f,h*.34f,w*.78f,h*.88f,219f,102f,false,paint)
                canvas.drawArc(w*.1f,h*.18f,w*.9f,h*.98f,224f,92f,false,paint)
            }
            "server" -> {
                for (y in listOf(.24f,.55f)) {
                    canvas.drawRoundRect(w*.23f,h*y,w*.77f,h*(y+.22f),h*.04f,h*.04f,paint)
                    canvas.drawPoint(w*.34f,h*(y+.11f),paint)
                    canvas.drawLine(w*.49f,h*(y+.11f),w*.65f,h*(y+.11f),paint)
                }
            }
            "settings" -> drawGearIcon(canvas, w, h, paint)
            "sliders" -> {
                for ((y,x) in listOf(.3f to .4f,.5f to .63f,.7f to .44f)) {
                    canvas.drawLine(w*.22f,h*y,w*(x-.08f),h*y,paint)
                    canvas.drawLine(w*(x+.08f),h*y,w*.78f,h*y,paint)
                    canvas.drawCircle(w*x,h*y,w*.075f,paint)
                }
            }
            "share" -> {
                path.moveTo(w*.33f,h*.45f);path.lineTo(w*.25f,h*.45f)
                path.lineTo(w*.25f,h*.77f);path.lineTo(w*.75f,h*.77f)
                path.lineTo(w*.75f,h*.45f);path.lineTo(w*.67f,h*.45f)
                path.moveTo(w*.5f,h*.58f);path.lineTo(w*.5f,h*.2f)
                path.moveTo(w*.35f,h*.35f);path.lineTo(w*.5f,h*.2f);path.lineTo(w*.65f,h*.35f)
                canvas.drawPath(path,paint)
            }
            "help" -> {
                canvas.drawCircle(w*.5f,h*.5f,w*.27f,paint)
                path.moveTo(w*.42f,h*.41f);path.cubicTo(w*.42f,h*.3f,w*.62f,h*.3f,w*.6f,h*.43f)
                path.cubicTo(w*.59f,h*.48f,w*.5f,h*.48f,w*.5f,h*.55f)
                canvas.drawPath(path,paint);canvas.drawPoint(w*.5f,h*.67f,paint)
            }
            else -> { canvas.drawCircle(w*.5f,h*.5f,w*.2f,paint);canvas.drawCircle(w*.5f,h*.5f,w*.035f,paint) }
        }
    }

    private fun tileColor() = ProductTileColors.of(kind, theme.dark)
}

internal object ProductTileColors {
    fun of(kind: String, dark: Boolean): Int = if (dark) darkTone(kind) else lightTone(kind)

    private fun darkTone(kind: String) = when (kind) {
        "notifications", "diagnostics", "share" -> 0xFFFF9F0A.toInt()
        "messages", "power" -> 0xFF30B05A.toInt()
        "calls" -> 0xFF34C759.toInt()
        "photos", "permissions" -> 0xFFAF52DE.toInt()
        "files", "swipeUp", "server", "help" -> 0xFF0A84FF.toInt()
        "clipboard", "accessibility", "settings", "sliders" -> 0xFF5E5CE6.toInt()
        "screen" -> 0xFF64D2FF.toInt()
        "copy", "mobile" -> 0xFF32ADE6.toInt()
        else -> 0xFF8E8E93.toInt()
    }

    private fun lightTone(kind: String) = when (kind) {
        "notifications", "diagnostics", "share" -> 0xFFC2410C.toInt()
        "messages", "power", "calls" -> 0xFF1B7F4B.toInt()
        "photos", "permissions" -> 0xFF9A3FC8.toInt()
        "files", "swipeUp", "server", "help" -> 0xFF2160E3.toInt()
        "clipboard", "accessibility", "settings", "sliders" -> 0xFF5E5CE6.toInt()
        "screen" -> 0xFF0F766E.toInt()
        "copy", "mobile" -> 0xFF0E7FA6.toInt()
        else -> 0xFF6B7280.toInt()
    }

    val kinds = listOf("notifications", "messages", "calls", "photos", "files", "clipboard", "screen", "accessibility",
        "swipeUp", "copy", "permissions", "power", "diagnostics", "settings", "sliders", "mobile", "server", "share", "help", "other")
}

internal val gearPath: Path = Path().apply {
    val steps = doubleArrayOf(-11.0, 7.2, -7.0, 10.0, 7.0, 10.0, 11.0, 7.2)
    for (tooth in 0 until 8) {
        for (step in 0 until 4) {
            val angle = Math.toRadians(tooth * 45.0 + steps[step * 2] - 90.0)
            val radius = steps[step * 2 + 1]
            val x = (12.0 + radius * Math.cos(angle)).toFloat()
            val y = (12.0 + radius * Math.sin(angle)).toFloat()
            if (tooth == 0 && step == 0) moveTo(x, y) else lineTo(x, y)
        }
        val valley = Math.toRadians(tooth * 45.0 + 22.5 - 90.0)
        lineTo((12.0 + 7.2 * Math.cos(valley)).toFloat(), (12.0 + 7.2 * Math.sin(valley)).toFloat())
    }
    close()
    addCircle(12f, 12f, 3f, Path.Direction.CW)
}

internal fun drawGearIcon(canvas: Canvas, w: Float, h: Float, paint: Paint) {
    val scale = minOf(w, h) / 24f
    val width = paint.strokeWidth
    canvas.save()
    canvas.translate((w - 24f * scale) / 2f, (h - 24f * scale) / 2f)
    canvas.scale(scale, scale)
    paint.strokeWidth = width / scale
    canvas.drawPath(gearPath, paint)
    paint.strokeWidth = width
    canvas.restore()
}
