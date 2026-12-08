package local.androidrelay.companion.product

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.os.Bundle
import android.text.format.Formatter
import android.view.View
import android.widget.CompoundButton
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import local.androidrelay.companion.UiText
import kotlin.math.max

internal object ProductResourceText {
    fun label(metric: ProductResourceMetric) = when (metric) {
        ProductResourceMetric.CPU -> "CPU"
        ProductResourceMetric.MEMORY -> "RAM"
        ProductResourceMetric.GPU -> "GPU"
        ProductResourceMetric.CPU_POWER -> UiText.text("CPU 추정 전력")
        ProductResourceMetric.DISK_READ -> UiText.text("디스크 읽기")
        ProductResourceMetric.DISK_WRITE -> UiText.text("디스크 쓰기")
    }

    fun value(context: Context, metric: ProductResourceMetric, snapshot: ProductResourceSnapshot?): String? = when (metric) {
        ProductResourceMetric.CPU -> snapshot?.cpuPercent?.let { String.format("%.0f%%", it) }
        ProductResourceMetric.MEMORY -> snapshot?.memoryBytes?.let { Formatter.formatShortFileSize(context, it) }
        ProductResourceMetric.GPU -> snapshot?.gpuPercent?.let { String.format("%.0f%%", it) }
        ProductResourceMetric.CPU_POWER -> snapshot?.cpuPowerWatts?.let { String.format("%.1f W", it) }
        ProductResourceMetric.DISK_READ -> ioValue(context,snapshot?.diskReadBytesPerSecond,snapshot?.diskReadBytes)
        ProductResourceMetric.DISK_WRITE -> ioValue(context,snapshot?.diskWriteBytesPerSecond,snapshot?.diskWriteBytes)
    }
    private fun ioValue(context: Context, rate: Double?, total: Long?): String? {
        if(rate == null && total == null) return null
        return graphValue(context,ProductResourceMetric.DISK_READ,rate)+" / "+UiText.text("누적")+" "+
            (total?.let { Formatter.formatShortFileSize(context,it) } ?: "--")
    }

    fun reason(metric: ProductResourceMetric, snapshot: ProductResourceSnapshot?): String? =
        reason(metric, snapshot?.unsupportedReasons ?: emptyMap())

    fun reason(metric: ProductResourceMetric, codes: Map<String, String>): String? {
        val code = codes[metric.wire]?.takeIf { it.isNotEmpty() } ?: return null
        return when (code) {
            "app_gpu_unavailable" -> UiText.text("앱 GPU 값을 읽지 못했어요")
            "app_energy_unavailable", "cpu_energy_unavailable" -> UiText.text("앱 전력 값을 읽지 못했어요")
            "app_disk_io_unavailable" -> UiText.text("앱 디스크 I/O 값을 읽을 수 없어요")
            else -> UiText.text("값을 읽지 못했어요")
        }
    }

    fun graphed(options: ProductResourceOptions): List<ProductResourceMetric> {
        val list = ProductResourceMetric.entries.filter { it in options.visibleMetrics }
        return list.ifEmpty { listOf(ProductResourceMetric.CPU, ProductResourceMetric.MEMORY, ProductResourceMetric.GPU) }
    }

    const val HISTORY_METRIC_COLUMNS = 3

    fun historyReason(code: String?): String? = when (code) {
        null -> null
        "mixed_measurement_segments" -> UiText.text("측정 기준이 달라 평균을 비교할 수 없어요")
        else -> UiText.text("기록을 읽지 못했어요")
    }

    fun graphValue(context: Context, metric: ProductResourceMetric, value: Double?): String = when {
        value == null -> "--"
        metric == ProductResourceMetric.MEMORY -> Formatter.formatShortFileSize(context, value.toLong())
        metric == ProductResourceMetric.CPU_POWER -> String.format("%.2f W", value)
        metric.isDiskIO -> Formatter.formatShortFileSize(context,value.toLong())+"/s"
        else -> String.format("%.1f%%", value)
    }
}

internal class ProductResourceChartData(
    val xs: FloatArray,
    val ys: FloatArray,
    val breaks: BooleanArray,
    val gaps: FloatArray,
    val maximum: Float,
) {
    val hasPoints get() = xs.isNotEmpty()

    companion object {
        fun from(window: ProductResourceHistoryWindow, metric: ProductResourceMetric): ProductResourceChartData {
            val span = (window.endMillis - window.startMillis).toDouble().coerceAtLeast(1.0)
            val points = window.points.filter { it.metrics[metric]?.average != null }.sortedBy { it.startMillis }
            val n = points.size
            val xs = FloatArray(n); val ys = FloatArray(n); val breaks = BooleanArray(n)
            val gaps = ArrayList<Float>()
            fun gap(fromMillis: Long, toMillis: Long) {
                gaps += (((fromMillis - window.startMillis) / span).toFloat()).coerceIn(0f, 1f)
                gaps += (((toMillis - window.startMillis) / span).toFloat()).coerceIn(0f, 1f)
            }
            var top = 0f
            var previous: ProductResourceHistoryPoint? = null
            points.forEachIndexed { i, point ->
                xs[i] = ((((point.startMillis + point.endMillis) / 2.0) - window.startMillis) / span).toFloat().coerceIn(0f, 1f)
                ys[i] = (point.metrics[metric]?.average ?: 0.0).toFloat()
                top = max(top, ys[i])
                val width = (point.endMillis - point.startMillis).coerceAtLeast(60_000L)
                val last = previous
                val joined = last != null && last.segment == point.segment && point.startMillis - last.endMillis <= width * 3 / 2
                breaks[i] = !joined
                if (last != null && point.startMillis - last.endMillis > width * 3 / 2) gap(last.endMillis, point.startMillis)
                previous = point
            }
            if (n == 0) { gaps += 0f; gaps += 1f } else {
                val first = points.first(); val finish = points.last()
                val firstWidth = (first.endMillis - first.startMillis).coerceAtLeast(60_000L)
                val lastWidth = (finish.endMillis - finish.startMillis).coerceAtLeast(60_000L)
                if (first.startMillis - window.startMillis > firstWidth * 3 / 2) gap(window.startMillis, first.startMillis)
                if (window.endMillis - finish.endMillis > lastWidth * 3 / 2) gap(finish.endMillis, window.endMillis)
            }
            return ProductResourceChartData(xs, ys, breaks, gaps.toFloatArray(), top)
        }
    }
}

internal class ProductResourceChartView(
    context: Context,
    private val theme: ProductTheme,
    private val mini: Boolean,
) : View(context) {
    private val density = context.resources.displayMetrics.density
    private val currentPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; strokeWidth = density * 1.5f; color = theme.accent
        strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
    }
    private val previousPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; strokeWidth = density * 1.25f; color = theme.secondary
        pathEffect = DashPathEffect(floatArrayOf(density * 4, density * 4), 0f)
    }
    private val dotPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val gapPaint = Paint().apply { color = theme.withAlpha(theme.label, if (theme.dark) 28 else 18) }
    private val basePaint = Paint().apply { color = theme.divider; strokeWidth = density }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = theme.secondary; textSize = density * 11 }
    private val path = Path()
    private var current: ProductResourceChartData? = null
    private var previous: ProductResourceChartData? = null
    private var maxLabel = ""

    fun setData(current: ProductResourceChartData?, previous: ProductResourceChartData?, maxLabel: String) {
        this.current = current; this.previous = previous; this.maxLabel = maxLabel
        invalidate()
    }

    override fun onDraw(canvas: Canvas) {
        val data = current ?: return
        val w = width.toFloat(); val h = height.toFloat()
        val pad = density * 3
        val top = pad + if (mini) 0f else density * 12
        val bottom = h - pad
        val ceiling = max(data.maximum, previous?.maximum ?: 0f).let { if (it <= 0f) 1f else it * 1.15f }
        var g = 0
        while (g + 1 < data.gaps.size) {
            canvas.drawRect(data.gaps[g] * w, top, data.gaps[g + 1] * w, bottom, gapPaint); g += 2
        }
        canvas.drawLine(0f, bottom, w, bottom, basePaint)
        if (!mini) previous?.let { drawSeries(canvas, it, previousPaint, w, top, bottom, ceiling) }
        drawSeries(canvas, data, currentPaint, w, top, bottom, ceiling)
        if (!mini && maxLabel.isNotEmpty()) canvas.drawText(maxLabel, 0f, density * 10, textPaint)
    }

    private fun drawSeries(canvas: Canvas, data: ProductResourceChartData, paint: Paint, w: Float, top: Float, bottom: Float, ceiling: Float) {
        path.rewind()
        dotPaint.color = paint.color
        val n = data.xs.size
        for (i in 0 until n) {
            val x = data.xs[i] * w
            val y = bottom - data.ys[i] / ceiling * (bottom - top)
            if (data.breaks[i]) path.moveTo(x, y) else path.lineTo(x, y)
            val alone = data.breaks[i] && (i == n - 1 || data.breaks[i + 1])
            if (alone) canvas.drawCircle(x, y, density * 1.75f, dotPaint)
        }
        canvas.drawPath(path, paint)
    }
}

internal class ProductResourceSettingsSection(
    private val activity: Activity,
    private val ui: ProductComponents,
) : LinearLayout(activity) {
    private val app = activity.applicationContext
    private var applying = false
    private val metricToggles = HashMap<ProductResourceMetric, CompoundButton>()
    private val metricRows = HashMap<ProductResourceMetric, View>()
    private val intervalRow: View
    private val recordToggle: CompoundButton
    private val recordRow: View
    private val backgroundToggle: CompoundButton
    private val backgroundRow: View
    private val retentionRow: View
    private val capacityRow: View

    init {
        orientation = VERTICAL
        ProductResourceMetric.entries.forEach { metric ->
            val toggle = ui.toggle(false, ProductResourceText.label(metric)) { value ->
                change { options -> options.copy(visibleMetrics = if (value) options.visibleMetrics + metric else options.visibleMetrics - metric) }
            }
            val sub = if (metric.isDiskIO) UiText.text("누적은 현재 프로세스 시작 이후, 기록 합계는 측정된 구간만 포함해요.")
                else if (metric == ProductResourceMetric.GPU || metric == ProductResourceMetric.CPU_POWER)
                UiText.text("읽을 수 없으면 --로 표시") else ""
            metricToggles[metric] = toggle
            metricRows[metric] = ui.settingsRow("diagnostics", ProductResourceText.label(metric), sub, toggle)
        }
        intervalRow = ui.settingsRow("settings", UiText.text("갱신 주기"), "--", action = { chooseInterval() })
        recordToggle = ui.toggle(false, UiText.text("기록")) { value -> change { it.copy(recordEnabled = value) } }
        recordRow = ui.settingsRow("diagnostics", UiText.text("기록"), UiText.text("기본은 꺼짐"), recordToggle)
        backgroundToggle = ui.toggle(false, UiText.text("백그라운드에서도 기록")) { value -> change { it.copy(backgroundRecordEnabled = value) } }
        backgroundRow = ui.settingsRow("diagnostics", UiText.text("백그라운드에서도 기록"), UiText.text("앱이 살아 있는 동안만"), backgroundToggle)
        retentionRow = ui.settingsRow("settings", UiText.text("보관 기간"), "--", action = { chooseRetention() })
        capacityRow = ui.settingsRow("settings", UiText.text("용량 상한"), "--", action = { chooseCapacity() })

        addView(ui.sectionCaption(UiText.text("기록")))
        addView(ui.group(null, recordRow, backgroundRow, intervalRow, retentionRow, capacityRow))
        addView(ui.sectionCaption(UiText.text("기록 보기")))
        addView(ui.group(null,
            *ProductResourceMetric.entries.map { metricRows.getValue(it) }.toTypedArray(),
            ui.settingsRow("diagnostics", UiText.text("앱 부하 기록"), "", action = {
                activity.startActivity(Intent(activity, ProductResourceHistoryActivity::class.java))
            }),
            ui.settingsRow("settings", UiText.text("기록 지우기"), "", action = { confirmClear() }),
        ))
        bind()
    }

    override fun onAttachedToWindow() { super.onAttachedToWindow(); bind() }

    private fun change(transform: (ProductResourceOptions) -> ProductResourceOptions) {
        if (applying) return
        try {
            ProductResourceMonitor.updateOptions(activity, transform(ProductResourceMonitor.options(activity)))
        } catch (error: IllegalStateException) {
            if (error.message != "unavailable") throw error
            Toast.makeText(activity, UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."), Toast.LENGTH_SHORT).show()
        }
        bind()
    }

    private fun TextView.showIfChanged(value: String) { if (text.toString() != value) text = value }

    private fun bind() {
        val options = ProductResourceMonitor.options(activity)
        applying = true
        try {
            ProductResourceMetric.entries.forEach { metric ->
                metricToggles[metric]?.isChecked = metric in options.visibleMetrics
            }
            ui.enabled(intervalRow, options.recordEnabled)
            ui.rowSubtitle(intervalRow)?.showIfChanged(UiText.format("{0}초", options.intervalSeconds))
            recordToggle.isChecked = options.recordEnabled
            backgroundToggle.isChecked = options.backgroundRecordEnabled
            backgroundToggle.isEnabled = options.recordEnabled
            ui.enabled(backgroundRow, options.recordEnabled)
            ui.enabled(retentionRow, options.recordEnabled)
            ui.enabled(capacityRow, options.recordEnabled)
            ui.rowSubtitle(retentionRow)?.showIfChanged(UiText.format("{0}일", options.retentionDays))
            ui.rowSubtitle(capacityRow)?.showIfChanged(UiText.format("{0} MiB", options.maximumBytes / (1024 * 1024)))
        } finally { applying = false }
    }

    private fun chooseInterval() {
        val values = listOf(1, 2, 5, 10, 30)
        AlertDialog.Builder(activity).setTitle(UiText.text("갱신 주기"))
            .setItems(values.map { UiText.format("{0}초", it) }.toTypedArray()) { _, which -> change { it.copy(intervalSeconds = values[which]) } }
            .setNegativeButton(UiText.text("취소"), null).show()
    }

    private fun chooseRetention() {
        val values = listOf(7, 30, 90)
        AlertDialog.Builder(activity).setTitle(UiText.text("보관 기간"))
            .setItems(values.map { UiText.format("{0}일", it) }.toTypedArray()) { _, which -> change { it.copy(retentionDays = values[which]) } }
            .setNegativeButton(UiText.text("취소"), null).show()
    }

    private fun chooseCapacity() {
        val values = listOf(16L, 32L, 64L)
        AlertDialog.Builder(activity).setTitle(UiText.text("용량 상한"))
            .setItems(values.map { UiText.format("{0} MiB", it) }.toTypedArray()) { _, which ->
                change { it.copy(maximumBytes = values[which] * 1024 * 1024) }
            }.setNegativeButton(UiText.text("취소"), null).show()
    }

    private fun confirmClear() {
        AlertDialog.Builder(activity).setTitle(UiText.text("앱 부하 기록을 지울까요?"))
            .setMessage(UiText.text("측정 기록만 지워요. 받은 파일과 캐시는 그대로예요."))
            .setNegativeButton(UiText.text("취소"), null)
            .setPositiveButton(UiText.text("지우기")) { _, _ -> clearHistory() }.show()
    }

    private fun clearHistory() {
        ProductResourceMonitor.clearHistoryResult(app) { cleared ->
            if (activity.isFinishing || activity.isDestroyed) return@clearHistoryResult
            if (cleared) {
                Toast.makeText(activity, UiText.text("앱 부하 기록을 지웠어요"), Toast.LENGTH_SHORT).show()
            } else {
                AlertDialog.Builder(activity).setTitle(UiText.text("앱 부하 기록을 지우지 못했어요"))
                    .setMessage(UiText.text("기록은 그대로 남아 있어요. 다시 시도해 주세요."))
                    .setNegativeButton(UiText.text("닫기"), null)
                    .setPositiveButton(UiText.text("다시 시도")) { _, _ -> clearHistory() }.show()
            }
        }
    }
}

class ProductResourceHistoryActivity : local.androidrelay.companion.LocalizedActivity() {
    private lateinit var ui: ProductComponents
    private lateinit var chart: ProductResourceChartView
    private lateinit var periodBox: LinearLayout
    private lateinit var metricBox: LinearLayout
    private lateinit var note: TextView
    private lateinit var recordAction: TextView
    private lateinit var stats: LinearLayout
    private var period = ProductResourcePeriod.DAY
    private var metric = ProductResourceMetric.CPU
    private var request = 0
    private var latest: ProductResourceHistoryComparison? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val theme = ProductTheme(this)
        ui = ProductComponents(this, theme)
        chart = ProductResourceChartView(this, theme, mini = false)
        periodBox = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        metricBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        note = ui.caption("").apply { setPadding(theme.dp(8), theme.dp(8), theme.dp(8), 0) }
        recordAction = ui.action(UiText.text("기록 켜기")) { enableRecording() }
        stats = ui.column()
        val body = ui.column().apply {
            setPadding(theme.dp(theme.gutter), theme.dp(4), theme.dp(theme.gutter), theme.dp(24))
            addView(periodBox)
            addView(metricBox, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            addView(chart, LinearLayout.LayoutParams(-1, theme.dp(180)).apply { topMargin = theme.dp(12) })
            addView(note)
            addView(recordAction, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(8) })
            addView(stats)
        }
        setContentView(ProductScreens.frame(this, ui, UiText.text("앱 부하 기록"), body))
        val options = ProductResourceMonitor.options(this)
        metric = ProductResourceText.graphed(options).first()
        buildChips()
    }

    private fun chip(title: String, selected: Boolean, action: () -> Unit) = ui.action(title, action = action).apply {
        if (selected) {
            setTextColor(ui.theme.accent)
            background = ui.theme.ripple(ui.theme.accentSoft, 8, stroke = null)
        }
        isSelected = selected
        contentDescription = title
    }

    private fun buildChips() {
        periodBox.removeAllViews(); metricBox.removeAllViews()
        listOf(ProductResourcePeriod.DAY to UiText.text("최근 1일"), ProductResourcePeriod.WEEK to UiText.text("최근 7일"),
            ProductResourcePeriod.MONTH to UiText.text("최근 30일")).forEachIndexed { index, (value, title) ->
            periodBox.addView(chip(title, value == period) { period = value; buildChips(); load() },
                LinearLayout.LayoutParams(0, -2, 1f).apply { if (index > 0) marginStart = ui.theme.dp(8) })
        }
        val metrics = ProductResourceText.graphed(ProductResourceMonitor.options(this))
        if (metric !in metrics) metric = metrics.first()
        val columns = ProductResourceText.HISTORY_METRIC_COLUMNS
        metrics.chunked(columns).forEachIndexed { rowIndex, rowMetrics ->
            metricBox.addView(LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                rowMetrics.forEachIndexed { index, value ->
                    addView(chip(ProductResourceText.label(value), value == metric) { metric = value; buildChips(); show() },
                        LinearLayout.LayoutParams(0, -2, 1f).apply { if (index > 0) marginStart = ui.theme.dp(8) })
                }
                repeat(columns - rowMetrics.size) {
                    addView(View(this@ProductResourceHistoryActivity), LinearLayout.LayoutParams(0, 1, 1f).apply { marginStart = ui.theme.dp(8) })
                }
            }, LinearLayout.LayoutParams(-1, -2).apply { if (rowIndex > 0) topMargin = ui.theme.dp(8) })
        }
        syncRecordAction()
    }

    private fun syncRecordAction() {
        recordAction.visibility = if (ProductResourceMonitor.options(this).recordEnabled) View.GONE else View.VISIBLE
    }

    private fun enableRecording() {
        try {
            ProductResourceMonitor.updateOptions(this, ProductResourceMonitor.options(this).copy(recordEnabled = true))
        } catch (error: IllegalStateException) {
            if (error.message != "unavailable") throw error
            Toast.makeText(this, UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."), Toast.LENGTH_SHORT).show()
        }
        syncRecordAction()
        load()
    }

    override fun onResume() {
        super.onResume()
        syncRecordAction()
        load()
    }

    override fun onPause() {
        request++
        super.onPause()
    }

    private fun load() {
        val ticket = ++request
        ProductResourceMonitor.history(this, period) { comparison ->
            if (ticket != request || isFinishing || isDestroyed) return@history
            latest = comparison
            show()
        }
    }

    private fun coverage(window: ProductResourceHistoryWindow, summary: ProductResourceMetricSummary?): String {
        val seconds = (window.endMillis - window.startMillis) / 1000.0
        if (summary == null || seconds <= 0) return "--"
        return String.format("%.0f%%", (summary.coverageSeconds / seconds * 100).coerceIn(0.0, 100.0))
    }

    private fun show() {
        val comparison = latest ?: return
        val options = ProductResourceMonitor.options(this)
        val windowReason = ProductResourceText.reason(metric, comparison.current.unsupportedReasons)
            ?: ProductResourceText.reason(metric, comparison.previous.unsupportedReasons)
        stats.removeAllViews()
        val optional = metric == ProductResourceMetric.GPU || metric == ProductResourceMetric.CPU_POWER
        if (optional && comparison.current.points.none { it.metrics.containsKey(metric) } &&
            comparison.previous.points.none { it.metrics.containsKey(metric) }) {
            chart.setData(null, null, "")
            note.visibility = View.VISIBLE
            note.text = windowReason ?: UiText.text(
                if (metric == ProductResourceMetric.GPU) "앱 GPU 값을 읽지 못했어요" else "앱 전력 값을 읽지 못했어요")
            return
        }
        val current = ProductResourceChartData.from(comparison.current, metric)
        val previous = ProductResourceChartData.from(comparison.previous, metric)
        chart.setData(if (current.hasPoints) current else null, if (previous.hasPoints) previous else null,
            ProductResourceText.graphValue(this, metric, max(current.maximum, previous.maximum).toDouble()))
        val unavailable = ProductResourceText.historyReason(comparison.unavailableReason)
            ?: ProductResourceText.historyReason(comparison.current.summaryUnavailableReason)
            ?: ProductResourceText.historyReason(comparison.previous.summaryUnavailableReason)
        note.text = when {
            comparison.unavailableReason != null -> UiText.text("기록을 읽지 못했어요")
            !current.hasPoints && !previous.hasPoints -> if (options.recordEnabled) UiText.text("이 기간에는 기록이 없어요") else UiText.text("기록이 꺼져 있어요")
            unavailable != null -> unavailable
            metric.isDiskIO -> windowReason ?: ""
            else -> ""
        }
        note.visibility = if (note.text.isEmpty()) View.GONE else View.VISIBLE
        fun group(title: String, window: ProductResourceHistoryWindow, empty: Boolean) {
            val summary = window.metrics[metric]
            val average = ui.valueRow(UiText.text("평균"), ProductResourceText.graphValue(this, metric, summary?.average))
            val maximum = ui.valueRow(UiText.text("최대"), ProductResourceText.graphValue(this, metric, summary?.maximum))
            val range = ui.valueRow(UiText.text("측정 범위"), coverage(window, summary))
            stats.addView(ui.sectionCaption(title))
            val rows = listOfNotNull(average.first, maximum.first, range.first,
                if (metric.isDiskIO) ui.valueRow(UiText.text("측정 합계"),
                    summary?.let { Formatter.formatShortFileSize(this, it.weightedSum.toLong()) } ?: "--").first else null)
            stats.addView(ui.group(null, *rows.toTypedArray()))
            if (empty) stats.addView(ui.caption(UiText.text("이 기간에는 기록이 없어요")).apply {
                setPadding(ui.theme.dp(8), ui.theme.dp(6), 0, 0)
            })
        }
        group(UiText.text("이번 기간"), comparison.current, !current.hasPoints)
        group(UiText.text("이전 기간"), comparison.previous, !previous.hasPoints)
    }
}
