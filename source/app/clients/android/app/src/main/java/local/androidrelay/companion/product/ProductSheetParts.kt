package local.androidrelay.companion.product

import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.text.Editable
import android.text.TextWatcher
import android.view.ContextThemeWrapper
import android.view.Gravity
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.AbsSeekBar
import android.widget.DatePicker
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TimePicker
import local.androidrelay.companion.R
import local.androidrelay.companion.UiText
import java.util.Calendar
import kotlin.math.abs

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

internal object ProductSheetPull {
    private const val FAR = 70f
    private const val FAST = .5f

    fun closes(moved: Float, speed: Float) = moved > FAR || speed > FAST
}

internal object ProductSheetLayout {
    fun pinActions(available: Int, actions: Int, minimumContent: Int) = available - actions >= minimumContent
}

private class ProductSheetDialog(activity: Activity) : Dialog(activity, R.style.Theme_AndroidRelay_Dialog) {
    var leaves = true
        private set

    override fun setCanceledOnTouchOutside(cancel: Boolean) {
        super.setCanceledOnTouchOutside(cancel)
        leaves = cancel
    }
}

private class ProductSheetFrame(activity: Activity, private val theme: ProductTheme, private val dialog: ProductSheetDialog) : FrameLayout(activity) {
    private val slop = ViewConfiguration.get(activity).scaledTouchSlop
    private var speed: VelocityTracker? = null
    private var able = false
    private var pulling = false
    private var fromX = 0f
    private var fromY = 0f

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val limit = resources.displayMetrics.heightPixels - theme.dp(48)
        val height = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) limit
            else minOf(MeasureSpec.getSize(heightMeasureSpec), limit)
        super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(height, MeasureSpec.AT_MOST))
    }

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            pulling = false
            fromX = event.rawX
            fromY = event.rawY
            able = dialog.leaves && free(this, event.x, event.y)
            follow(event, fresh = true)
        } else if (able && !pulling) {
            follow(event)
            if (event.actionMasked == MotionEvent.ACTION_MOVE) begin(event)
        }
        return pulling
    }

    private fun begin(event: MotionEvent) {
        val down = event.rawY - fromY
        if (down < slop || down <= abs(event.rawX - fromX)) return
        pulling = true
        fromY = event.rawY
        getChildAt(0)?.animate()?.cancel()
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val sheet = getChildAt(0) ?: return false
        if (!able) return super.onTouchEvent(event)
        if (event.actionMasked != MotionEvent.ACTION_DOWN) follow(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                if (!pulling) begin(event)
                if (pulling) sheet.translationY = (event.rawY - fromY).coerceAtLeast(0f)
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                val gone = pulling && event.actionMasked == MotionEvent.ACTION_UP && dialog.leaves && ProductSheetPull.closes(sheet.translationY / theme.px(1f), fall())
                pulling = false
                speed?.recycle()
                speed = null
                if (gone) dialog.cancel()
                else sheet.animate().translationY(0f).setInterpolator(ProductMotion.curve).setDuration(BACK_MS).start()
            }
        }
        return true
    }

    private fun follow(event: MotionEvent, fresh: Boolean = false) {
        if (fresh) speed?.clear()
        val own = speed ?: VelocityTracker.obtain().also { speed = it }
        val x = event.x
        val y = event.y
        event.setLocation(event.rawX, event.rawY)
        own.addMovement(event)
        event.setLocation(x, y)
    }

    private fun fall(): Float {
        val own = speed ?: return 0f
        own.computeCurrentVelocity(1)
        return own.yVelocity / theme.px(1f)
    }

    private fun free(view: View, x: Float, y: Float): Boolean {
        if (view.canScrollVertically(-1) || view is AbsSeekBar || view is TimePicker || view is DatePicker) return false
        if (view !is ViewGroup) return true
        for (index in 0 until view.childCount) {
            val child = view.getChildAt(index)
            val inX = x + view.scrollX - child.left
            val inY = y + view.scrollY - child.top
            if (child.visibility == VISIBLE && inX >= 0 && inY >= 0 && inX < child.width && inY < child.height && !free(child, inX, inY)) return false
        }
        return true
    }

    private companion object { const val BACK_MS = 300L }
}

internal class ProductChoice(val title: String, val detail: String? = null, val enabled: Boolean = true)

internal abstract class ProductSheetParts(activity: Activity, theme: ProductTheme) : ProductRowParts(activity, theme) {
    fun sheet(
        title: CharSequence,
        line: CharSequence? = null,
        content: View? = null,
        actions: List<ProductDialogAction> = emptyList(),
        input: Boolean = false,
        onCancel: (() -> Unit)? = null,
        onDismiss: (() -> Unit)? = null,
        headed: Boolean = true,
    ): Dialog = present(input, onCancel, onDismiss) { dialog ->
        val block = column().apply {
            clipToPadding = false
            setPadding(theme.dp(24), theme.dp(28), theme.dp(24), theme.dp(if (actions.isEmpty()) 8 else 0))
            if (headed) addView(heading(title), LinearLayout.LayoutParams(-1, -2))
            if (line != null) addView(line(line), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(6) })
            if (content != null) {
                addView(content, if (headed) sheetSpace(content) else LinearLayout.LayoutParams(-1, -2))
                if (content is LinearLayout && content !is ProductPanel && content.background == null) toEdges(content)
            }
        }
        val body = column().apply { addView(block, LinearLayout.LayoutParams(-1, -2)) }
        val scroll = scrollable(body)
        val footer = if (actions.isEmpty()) null else buttons(actions, dialog, scroll)
        val inset = footer?.paddingBottom ?: 0
        object : LinearLayout(activity) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                if (footer != null && MeasureSpec.getMode(heightMeasureSpec) != MeasureSpec.UNSPECIFIED) {
                    footer.measure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
                    val room = MeasureSpec.getSize(heightMeasureSpec) - paddingBottom
                    val height = footer.measuredHeight - footer.paddingBottom + inset
                    val field = body.findFocus() as? EditText
                    val minimum = maxOf(theme.dp(ProductTheme.MIN_TARGET_DP), field?.let(ProductDraftLayout::lineHeight) ?: 0)
                    val pin = ProductSheetLayout.pinActions(room, height, minimum)
                    val target = if (pin) this else body
                    if (footer.parent !== target) {
                        (footer.parent as? ViewGroup)?.removeView(footer)
                        footer.setPadding(footer.paddingLeft, 0, footer.paddingRight, if (pin) inset else theme.dp(8))
                        target.addView(footer, LayoutParams(-1, -2))
                    }
                }
                super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            }
        }.apply {
            orientation = LinearLayout.VERTICAL
            background = theme.roundedTop(theme.surface, 18)
            clipChildren = true
            clipToOutline = true
            accessibilityPaneTitle = title
            addView(scroll, LinearLayout.LayoutParams(-1, -2, 1f))
            if (footer != null) addView(footer, LinearLayout.LayoutParams(-1, -2))
        }
    }.also { if (input && content != null) keepTyped(it, content) }

    fun toEdges(content: LinearLayout) {
        val place = content.layoutParams as? LinearLayout.LayoutParams ?: LinearLayout.LayoutParams(-1, -2)
        if (place.width != LinearLayout.LayoutParams.MATCH_PARENT || place.marginStart < 0) return
        val side = theme.dp(ProductPlace.SHEET.start)
        content.clipToPadding = false
        content.setPadding(content.paddingLeft + side, content.paddingTop, content.paddingRight + side, content.paddingBottom)
        content.layoutParams = place.apply {
            marginStart -= side
            marginEnd -= side
        }
    }

    private fun keepTyped(dialog: Dialog, content: View) {
        val fields = content.getFocusables(View.FOCUS_FORWARD).filterIsInstance<EditText>()
        val before = fields.map { it.text.toString() }
        fields.forEach { field ->
            field.addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(text: CharSequence, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(text: CharSequence, start: Int, before: Int, count: Int) {}
                override fun afterTextChanged(text: Editable) =
                    dialog.setCanceledOnTouchOutside(fields.map { it.text.toString() } == before)
            })
        }
        fields.firstOrNull()?.requestFocus()
    }

    private fun sheetSpace(content: View) = (content.layoutParams as? LinearLayout.LayoutParams ?: LinearLayout.LayoutParams(-1, -2)).apply {
        topMargin = theme.dp(if (content is ProductPanel) 10 else 16)
    }

    fun rule() = View(activity).apply {
        setBackgroundColor(theme.border)
        layoutParams = LinearLayout.LayoutParams(-1, theme.dp(1).coerceAtLeast(1))
    }

    private fun buttons(actions: List<ProductDialogAction>, dialog: Dialog, scroll: ScrollView) = column().apply {
        setPadding(theme.dp(24), 0, theme.dp(24), theme.dp(24))
        val divider = rule()
        (divider.layoutParams as LinearLayout.LayoutParams).apply { bottomMargin = theme.dp(18) - height }
        addView(divider)
        fun updateDivider() {
            divider.visibility = if (scroll.canScrollVertically(1)) View.VISIBLE else View.INVISIBLE
        }
        scroll.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateDivider() }
        scroll.setOnScrollChangeListener { _, _, _, _, _ -> updateDivider() }
        fun view(choice: ProductDialogAction, index: Int): View {
            val run = {
                if (!choice.keepOpen) dialog.dismiss()
                choice.run(dialog)
            }
            val button = if (choice.role == ProductDialogAction.Role.PRIMARY) mainButton(choice.title, run)
                else ghostButton(choice.title, choice.role == ProductDialogAction.Role.DANGER, run)
            button.id = when (index) {
                actions.lastIndex -> android.R.id.button1
                0 -> android.R.id.button2
                else -> android.R.id.button3
            }
            return button
        }
        val views = actions.mapIndexed { index, choice -> view(choice, index) }
        views.dropLast(2).forEach { addView(it, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = theme.dp(8) }) }
        addView(actionRow(*views.takeLast(2).toTypedArray()))
    }

    fun message(title: String, message: String, actions: List<ProductDialogAction>, onCancel: (() -> Unit)? = null): Dialog =
        sheet(title, message, actions = actions, onCancel = onCancel)

    fun help(title: String, message: String, closed: (() -> Unit)? = null) {
        sheet(title, message, actions = listOf(ProductDialogAction(UiText.text("닫기"))), onDismiss = closed)
    }

    fun confirm(
        title: String,
        message: String,
        effect: String,
        danger: Boolean = false,
        cancel: String = UiText.text("취소"),
        onCancel: (() -> Unit)? = null,
        action: () -> Unit,
    ) = message(title, message, listOf(
        ProductDialogAction(cancel) { onCancel?.invoke() },
        ProductDialogAction(effect, if (danger) ProductDialogAction.Role.DANGER else ProductDialogAction.Role.PRIMARY) { action() },
    ), onCancel)

    fun choices(
        title: String,
        options: List<ProductChoice>,
        selected: Int? = null,
        line: String? = null,
        foot: List<String> = emptyList(),
        onCancel: (() -> Unit)? = null,
        choose: (Int) -> Unit,
    ): Dialog {
        lateinit var shown: Dialog
        val rows = sheetRows()
        options.forEachIndexed { index, option ->
            val pick = {
                shown.dismiss()
                choose(index)
            }
            rows.addView(enabled(if (selected == null) row(option.title, option.detail.orEmpty(), mark = ProductMark.NONE, action = pick)
                else choiceRow(option.title, index == selected, option.detail, pick), option.enabled))
        }
        val content = if (foot.isEmpty()) rows else column().apply {
            clipToPadding = false
            addView(rows)
            foot.forEach { addView(note(it).apply { setPadding(0, theme.dp(10), 0, 0) }) }
        }
        shown = sheet(title, line, content, onCancel = onCancel)
        return shown
    }

    fun choices(title: String, labels: List<String>, selected: Int? = null, onCancel: (() -> Unit)? = null, choose: (Int) -> Unit): Dialog =
        choices(title, labels.map { ProductChoice(it) }, selected, onCancel = onCancel, choose = choose)

    fun edit(
        title: String,
        field: EditText,
        description: String? = null,
        effect: String = UiText.text("저장"),
        validate: (String) -> String?,
        save: (String) -> Boolean,
    ): Dialog {
        val error = fieldError()
        val form = column().apply {
            addView(field, LinearLayout.LayoutParams(-1, -2))
            addView(error, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
        }
        return sheet(title, description, form, input = true, actions = listOf(
            ProductDialogAction(UiText.text("취소")),
            ProductDialogAction(effect, ProductDialogAction.Role.PRIMARY, keepOpen = true) { shown ->
                val value = field.text.toString()
                val problem = validate(value)
                error.text = problem
                error.visibility = if (problem == null) View.GONE else View.VISIBLE
                if (problem != null) field.requestFocus()
                else if (save(value)) shown.dismiss()
            },
        ))
    }

    fun fieldError() = caption("").apply {
        setTextColor(theme.danger)
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }

    fun date(title: String, start: Calendar, earliest: Long? = null, next: (Int, Int, Int) -> Unit): Dialog {
        val date = DatePicker(ContextThemeWrapper(activity, R.style.Theme_AndroidRelay_Dialog)).apply {
            if (earliest != null) minDate = earliest
            updateDate(start.get(Calendar.YEAR), start.get(Calendar.MONTH), start.get(Calendar.DAY_OF_MONTH))
        }
        return sheet(title, content = date, actions = listOf(
            ProductDialogAction(UiText.text("취소")),
            ProductDialogAction(UiText.text("다음"), ProductDialogAction.Role.PRIMARY) {
                date.clearFocus()
                next(date.year, date.month, date.dayOfMonth)
            },
        ))
    }

    fun time(
        title: String,
        start: Calendar,
        effect: String,
        onCancel: (() -> Unit)? = null,
        problem: (Int, Int) -> String? = { _, _ -> null },
        moved: ((Int, Int) -> Unit)? = null,
        choose: (Int, Int) -> Unit,
    ): Dialog {
        val time = TimePicker(ContextThemeWrapper(activity, R.style.Theme_AndroidRelay_Dialog)).apply {
            setIs24HourView(android.text.format.DateFormat.is24HourFormat(activity))
            hour = start.get(Calendar.HOUR_OF_DAY)
            minute = start.get(Calendar.MINUTE)
            if (moved != null) setOnTimeChangedListener { _, hour, minute -> moved(hour, minute) }
        }
        val error = fieldError()
        val form = column().apply {
            addView(time, LinearLayout.LayoutParams(-1, -2))
            addView(error, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
        }
        return sheet(title, content = form, onCancel = onCancel, actions = listOf(
            ProductDialogAction(UiText.text("취소")) { onCancel?.invoke() },
            ProductDialogAction(effect, ProductDialogAction.Role.PRIMARY, keepOpen = true) { shown ->
                if (time.validateInput()) {
                    time.clearFocus()
                    val wrong = problem(time.hour, time.minute)
                    error.text = wrong
                    error.visibility = if (wrong == null) View.GONE else View.VISIBLE
                    if (wrong == null) {
                        shown.dismiss()
                        choose(time.hour, time.minute)
                    }
                }
            },
        ))
    }

    fun fullScreen(title: CharSequence, content: View, back: () -> Unit): Dialog {
        val dialog = object : Dialog(activity, R.style.Theme_AndroidRelay_Dialog) {
            @Deprecated("Deprecated in Java")
            override fun onBackPressed() = back()
        }
        dialog.setTitle(title)
        dialog.setCanceledOnTouchOutside(false)
        dialog.setContentView(content, ViewGroup.LayoutParams(-1, -1))
        dialog.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
            setWindowAnimations(0)
            setElevation(0f)
            setLayout(-1, -1)
            statusBarColor = Color.TRANSPARENT
            navigationBarColor = Color.TRANSPARENT
            isNavigationBarContrastEnforced = false
            isStatusBarContrastEnforced = false
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                setDecorFitsSystemWindows(false)
                attributes = attributes.apply {
                    fitInsetsTypes = 0
                    layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                }
            } else {
                attributes = attributes.apply { layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES }
                addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_INSET_DECOR)
                @Suppress("DEPRECATION")
                decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
            }
        }
        return dialog
    }

    private fun scrollable(content: View) = ScrollView(activity).apply {
        isVerticalScrollBarEnabled = false
        overScrollMode = View.OVER_SCROLL_IF_CONTENT_SCROLLS
        addView(content, FrameLayout.LayoutParams(-1, -2))
    }

    private fun present(input: Boolean, onCancel: (() -> Unit)? = null, onDismiss: (() -> Unit)? = null, build: (Dialog) -> View): Dialog {
        val dialog = ProductSheetDialog(activity)
        val metrics = activity.resources.displayMetrics
        val root = ProductSheetFrame(activity, theme, dialog)
        val shown = build(dialog)
        root.addView(shown, FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM))
        dialog.setContentView(root)
        dialog.setCanceledOnTouchOutside(true)
        if (onCancel != null) dialog.setOnCancelListener { onCancel() }
        if (onDismiss != null) dialog.setOnDismissListener { onDismiss() }
        val width = minOf(metrics.widthPixels, theme.dp(ProductTheme.SHEET_WIDTH))
        dialog.window?.apply {
            setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))
            addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
            setDimAmount(.5f)
            setGravity(Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL)
            setWindowAnimations(R.style.Animation_AndroidRelay_Sheet)
            if (android.os.Build.VERSION.SDK_INT >= 30) {
                addFlags(WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN)
                setDecorFitsSystemWindows(false)
                attributes = attributes.apply { fitInsetsTypes = 0 }
                val bottom = shown.paddingBottom
                root.setOnApplyWindowInsetsListener { _, insets ->
                    val room = insets.getInsets(WindowInsets.Type.navigationBars() or WindowInsets.Type.ime()).bottom
                    if (shown.paddingBottom != bottom + room) {
                        shown.setPadding(shown.paddingLeft, shown.paddingTop, shown.paddingRight, bottom + room)
                        root.post { if (root.measuredHeight != root.height) root.requestLayout() }
                    }
                    WindowInsets.CONSUMED
                }
            }
            @Suppress("DEPRECATION")
            setSoftInputMode(ProductDialogAction.softInputMode(input))
        }
        dialog.show()
        dialog.window?.setLayout(width, WindowManager.LayoutParams.WRAP_CONTENT)
        return dialog
    }
}
