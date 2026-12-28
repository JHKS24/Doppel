package local.androidrelay.companion.product

import android.app.Activity
import android.app.Dialog
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.os.Handler
import android.os.Looper
import android.os.Parcelable
import android.text.InputFilter
import android.text.InputType
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import java.util.concurrent.Executors

internal object ProductStorageModel {
    private val executor = Executors.newSingleThreadExecutor { Thread(it, "product-storage").apply { isDaemon = true } }
    private val main = Handler(Looper.getMainLooper())
    private val listeners = LinkedHashSet<() -> Unit>()
    private var generation = 0

    var snapshot: ProductStorageSnapshot? = null
        private set
    var busy = false
        private set
    var failed = false
        private set
    var readFailed = false
        private set

    fun addListener(listener: () -> Unit) { listeners += listener }
    fun removeListener(listener: () -> Unit) { listeners -= listener }
    private fun notifyListeners() = listeners.toList().forEach { it() }

    fun refresh(context: Context) {
        if (!busy) submit(context, null)
    }

    fun change(context: Context, mutate: (Context) -> Unit) = submit(context, mutate)

    private fun submit(context: Context, mutate: ((Context) -> Unit)?) {
        val app = context.applicationContext
        val ticket = ++generation
        busy = true
        notifyListeners()
        executor.execute {
            var error = false
            try { mutate?.invoke(app) } catch (_: Exception) { error = true }
            val result = try { ProductStorage.snapshot(app) } catch (_: Exception) { null }
            main.post {
                if (ticket != generation) return@post
                busy = false
                if (result != null) snapshot = result
                failed = error
                readFailed = result == null
                notifyListeners()
            }
        }
    }
}

internal class ProductShareBar(context: Context, private val colors: List<Int>, private val gap: Int) : View(context) {
    private val paint = Paint()
    private var parts = emptyList<Long>()

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    fun show(next: List<Long>) {
        if (next == parts) return
        parts = next
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val shown = parts.indices.filter { parts[it] > 0 }
        val total = parts.sum()
        if (total <= 0) {
            paint.color = colors.last()
            canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), paint)
            return
        }
        val room = width - gap * (shown.size - 1f)
        val least = gap.toFloat()
        val spare = room - least * shown.size
        var left = 0f
        shown.forEach { index ->
            val right = left + least + spare * parts[index] / total
            paint.color = colors[index]
            canvas.drawRect(left, 0f, right, height.toFloat(), paint)
            left = right + gap
        }
    }
}

internal class ProductStoragePage(private val activity: Activity, private val ui: ProductComponents) : LinearLayout(activity) {
    private val theme = ui.theme
    private val colors = listOf(theme.accent, theme.secondary, theme.off)
    private val number = ui.bigFigure("")
    private val unit = ui.text("", ProductType.SHEET, theme.secondary)
    private val used = LinearLayout(activity)
    private val bar = ProductShareBar(activity, colors, theme.dp(2))
    private val parts = listOf("캐시", "앱 데이터", "앱").mapIndexed { index, name ->
        ui.row(UiText.text(name, "storage"), value = "", leading = View(activity).apply {
            background = theme.rounded(colors[index], 2)
            layoutParams = LayoutParams(theme.dp(10), theme.dp(10))
        })
    }
    private var policy = ProductStorage.policy(activity)
    private var editor: Pair<Dialog, EditText>? = null
    val limitDraft get() = editor?.takeIf { it.first.isShowing }?.second?.onSaveInstanceState()
    private var wanted: ProductCachePolicy? = null
    private var writing = false
    private val cleanup = ui.switchRow(UiText.text("자동으로 지우기"), policy.automaticCleanup) { value ->
        if (!writing) change { copy(automaticCleanup = value) }
    }
    private val limit = ui.row(UiText.text("캐시 상한"), mark = ProductMark.CHOOSE, action = ::chooseLimit)
    private val days = ui.row(UiText.text("보관 기간"), mark = ProductMark.CHOOSE, action = ::chooseDays)
    private val clear = ui.ghostButton(UiText.text("캐시 지우기"), action = ::clearCache)
    private val problem = ui.note("").apply {
        setTextColor(theme.warning)
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    private var clearing = false
    private val listener: () -> Unit = ::draw

    init {
        orientation = VERTICAL
        val side = theme.dp(8)
        addView(used.apply {
            setPadding(side, 0, side, 0)
            addView(number)
            addView(unit, LayoutParams(-2, -2).apply { marginStart = theme.dp(6) })
        }, LayoutParams(-1, -2))
        addView(bar, LayoutParams(-1, theme.dp(8)).apply { setMargins(side, theme.dp(18), side, theme.dp(24)) })
        addView(ui.panel(*parts.toTypedArray()))
        addView(problem)
        addView(ui.sectionCaption(UiText.text("캐시")))
        addView(ui.panel(cleanup, limit, days))
        addView(ui.space(14))
        addView(clear, LayoutParams(-1, -2))
        addView(ui.note(UiText.text("다시 만들 수 있는 앱 아이콘만 지워요. 받은 파일과 기록, 보내려고 기다리는 것은 그대로 있어요.")))
        draw()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        ProductStorageModel.addListener(listener)
        draw()
    }

    override fun onDetachedFromWindow() {
        editor?.first?.dismiss()
        editor = null
        ProductStorageModel.removeListener(listener)
        super.onDetachedFromWindow()
    }

    private fun draw() {
        val reading = ProductStorageModel.snapshot
        val total = reading?.let { ProductSize.parts(it.totalBytes, ProductStorage.UNIT) }
        number.text = total?.first ?: "--"
        unit.text = total?.second.orEmpty()
        val sizes = reading?.let { listOf(it.cacheBytes, (it.dataBytes - it.cacheBytes).coerceAtLeast(0), it.applicationBytes) }
        parts.forEachIndexed { index, row -> row.showValue(sizes?.let { ProductSize.text(it[index], ProductStorage.UNIT) } ?: "--") }
        bar.show(sizes.orEmpty())
        used.contentDescription = reading?.let { UiText.format("전체 사용량 {0}", ProductSize.text(it.totalBytes, ProductStorage.UNIT)) }
        val busy = ProductStorageModel.busy
        if (!busy) wanted = null
        policy = wanted ?: ProductStorage.policy(activity)
        writing = true
        cleanup.toggle?.isChecked = policy.automaticCleanup
        writing = false
        limit.showValue(UiText.format("{0} MB", policy.limitMiB))
        days.showValue(UiText.format("{0}일", policy.retentionDays))
        val editable = !busy || !clearing
        ui.enabled(cleanup, editable)
        ui.enabled(limit, editable)
        ui.enabled(days, editable && policy.automaticCleanup)
        clear.isEnabled = !busy
        val words = when {
            busy -> ""
            ProductStorageModel.failed -> UiText.text("작업을 완료하지 못했어요. 다시 시도해 주세요.")
            ProductStorageModel.readFailed -> UiText.text("사용량을 읽지 못했어요. 캐시는 지울 수 있어요.")
            else -> ""
        }
        problem.text = words
        problem.visibility = if (words.isEmpty()) View.GONE else View.VISIBLE
        if (clearing && !busy) {
            clearing = false
            if (!ProductStorageModel.failed) ui.toast(UiText.text("캐시를 지웠어요"))
        }
    }

    private fun change(edit: ProductCachePolicy.() -> ProductCachePolicy) {
        wanted = policy.edit()
        ProductStorageModel.change(activity) { ProductStorage.setPolicy(it, edit) }
    }

    private fun chooseLimit() {
        val known = ProductCachePolicy.limits
        val own = policy.limitMiB !in known
        val titles = known.map { UiText.format("{0} MB", it) } +
            if (own) UiText.format("직접 입력, {0} MB", policy.limitMiB) else UiText.text("직접 입력", "size")
        ui.choices(UiText.text("캐시 상한"), titles.map { ProductChoice(it) }, if (own) known.size else known.indexOf(policy.limitMiB),
            line = UiText.text("넘으면 오래 쓰지 않은 것부터 지워요.")) { which ->
            if (which < known.size) change { copy(limitMiB = known[which]) } else typeLimit()
        }
    }

    fun typeLimit(saved: Parcelable? = null) {
        val range = ProductCachePolicy.allowedLimits
        val field = ui.field(UiText.text("캐시 상한")).apply {
            inputType = InputType.TYPE_CLASS_NUMBER
            filters = arrayOf(InputFilter.LengthFilter(4))
            setText(policy.limitMiB.toString())
            selectAll()
        }
        val line = UiText.format("{0} MB에서 {1} MB까지 정할 수 있어요.", range.first, range.last)
        val dialog = ui.edit(UiText.text("캐시 상한"), field, line, validate = { if (it.trim().toIntOrNull() in range) null else line }) { value ->
            change { copy(limitMiB = value.trim().toInt()) }
            true
        }
        editor = dialog to field
        if (saved != null) field.onRestoreInstanceState(saved)
    }

    private fun chooseDays() {
        val values = ProductCachePolicy.days
        ui.choices(UiText.text("보관 기간"), values.map { UiText.format("{0}일", it) }, values.indexOf(policy.retentionDays)) {
            change { copy(retentionDays = values[it]) }
        }
    }

    private fun clearCache() {
        clearing = true
        ProductStorageModel.change(activity) { ProductStorage.clearCache(it) }
    }
}
