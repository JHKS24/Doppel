package local.androidrelay.companion.product

import android.app.Activity
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText

internal class ProductLoadPage(private val activity: Activity, private val ui: ProductComponents) : LinearLayout(activity) {
    private val theme = ui.theme
    private val app = activity.applicationContext
    private val metrics = ui.column()
    private val figures = ui.column()
    private val moment = ui.line("")
    private val number = ui.bigFigure("--")
    private val highest = ui.line("").apply { fontFeatureSettings = ProductBasicParts.TABULAR }
    private val chart = ProductLoadChart(activity, ui, ::pick)
    private val note = ui.caption("").apply { accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE }
    private val periods = ui.segments(ProductResourcePeriod.entries.map { UiText.format("{0}일", it.days) }, period.ordinal) {
        period = ProductResourcePeriod.entries[it]
        load()
    }
    private val previous = ui.valueRow(UiText.text("이전 기간")).apply {
        title.layoutParams.width = LayoutParams.WRAP_CONTENT
        title.compoundDrawablePadding = theme.dp(8)
        title.setCompoundDrawablesRelative(null, null, chart.previousSample(), null)
    }
    private val coverage = ui.valueRow(UiText.text("기록된 시간"))
    private val total = ui.valueRow(UiText.text("측정 합계"))
    private val comparison = ui.column()
    private val record = ui.switchRow(UiText.text("기록 남기기"), false) { value -> change { it.copy(recordEnabled = value) } }
    private val background = ui.switchRow(UiText.text("백그라운드에서도 기록"), false, UiText.text("앱이 꺼지면 기록도 멈춰요")) { value ->
        change { it.copy(backgroundRecordEnabled = value) }
    }
    private val interval = ui.row(UiText.text("갱신 주기"), mark = ProductMark.CHOOSE, action = ::chooseInterval)
    private val retention = ui.row(UiText.text("보관 기간"), mark = ProductMark.CHOOSE, action = ::chooseRetention)
    private val capacity = ui.row(UiText.text("용량 상한"), mark = ProductMark.CHOOSE, action = ::chooseCapacity)
    private val chosen = ui.row(UiText.text("항목 고르기"), mark = ProductMark.CHOOSE, action = ::chooseMetrics)
    private var tabsFor: List<ProductResourceMetric>? = null
    private var latest: ProductResourceHistoryComparison? = null
    private var bins: List<ProductLoadBin> = emptyList()
    private var request = 0
    private var applying = false
    private var barChosen = false
    private val twentyFour get() = android.text.format.DateFormat.is24HourFormat(activity)
    private val again = Runnable { if (barChosen || ProductSettings(app).off) loadLater() else load() }

    init {
        orientation = VERTICAL
        clipChildren = false
        val side = theme.dp(8)
        addView(metrics.apply { clipChildren = false }, LayoutParams(-1, -2).apply {
            marginStart = -theme.dp(ProductTheme.GUTTER)
            marginEnd = -theme.dp(ProductTheme.GUTTER)
        })
        addView(figures.apply {
            setPadding(side, theme.dp(22), side, theme.dp(22))
            addView(moment)
            addView(LinearLayout(activity).apply {
                gravity = Gravity.BOTTOM
                addView(number, LayoutParams(0, -2, 1f))
                addView(highest)
            }, LayoutParams(-1, -2))
            addView(chart, LayoutParams(-1, -2).apply { topMargin = theme.dp(12) })
            addView(note, LayoutParams(-1, -2).apply { topMargin = theme.dp(12) })
        })
        addView(periods, LayoutParams(-1, -2).apply { bottomMargin = theme.dp(16) })
        addView(comparison)
        addView(ui.panel(record, background))
        addView(ui.space(14))
        addView(ui.panel(interval, retention, capacity, chosen))
        addView(ui.space(14))
        addView(ui.panel(ui.row(UiText.text("기록 지우기"), mark = ProductMark.NONE, action = ::confirmClear)))
        bind()
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility == VISIBLE) { bind(); load() } else stop()
    }

    override fun onDetachedFromWindow() {
        stop()
        super.onDetachedFromWindow()
    }

    private fun stop() {
        request++
        removeCallbacks(again)
    }

    private fun loadLater() {
        removeCallbacks(again)
        if (ProductResourceMonitor.options(activity).recordEnabled) postDelayed(again, MINUTE - System.currentTimeMillis() % MINUTE + 1_000)
    }

    private fun load() {
        if (tabsFor.isNullOrEmpty()) return stop()
        val ticket = ++request
        ProductResourceMonitor.history(activity, period) { found ->
            if (ticket != request || activity.isFinishing || activity.isDestroyed) return@history
            latest = found
            show()
        }
        loadLater()
    }

    private fun show() {
        val found = latest
        val current = found?.current
        val count = ProductLoadBin.count(period)
        bins = current?.let { ProductLoadBin.of(it, metric, count) }.orEmpty()
        val comparison = found?.takeIf { it.current.canCompare(metric, it.previous) }
        val before = comparison?.let { ProductLoadBin.of(it.previous, metric, count) }.orEmpty()
        val top = ProductLoadWords.ceiling(metric, (bins + before).mapNotNull { it.average }.maxOrNull() ?: 0.0)
        val measured = bins.any { it.average != null }
        chart.show(ProductLoadChart.Data(
            (bins.ifEmpty { List(count) { ProductLoadBin(0, 0, null) } }).map { bin ->
                val average = bin.average ?: return@map ProductLoadChart.Bar(null, "")
                ProductLoadChart.Bar((average / top).toFloat(), "${ProductLoadWords.name(period, bin, twentyFour)}, ${ProductLoadWords.value(metric, average)}")
            },
            before.map { bin -> bin.average?.let { (it / top).toFloat() } },
            if (measured || before.any { it.average != null }) ProductLoadWords.value(metric, top) else "",
            if (current == null) emptyList() else listOf(ProductLoadWords.moment(period, current.startMillis, twentyFour),
                ProductLoadWords.moment(period, (current.startMillis + current.endMillis) / 2, twentyFour),
                UiText.text(if (period == ProductResourcePeriod.DAY) "지금" else "오늘")),
        ))
        pick(null)
        note.text = found?.let { ProductLoadWords.problem(metric, it, ProductResourceMonitor.options(activity).recordEnabled) }.orEmpty()
        note.visibility = if (note.text.isEmpty()) View.GONE else View.VISIBLE
        compare(comparison)
    }

    private fun pick(index: Int?) {
        val bin = index?.let { bins.getOrNull(it) }
        val summary = latest?.current?.metrics?.get(metric)
        barChosen = bin != null
        moment.text = bin?.let { ProductLoadWords.name(period, it, twentyFour) } ?: UiText.text("평균")
        number.text = ProductLoadWords.value(metric, if (bin != null) bin.average else summary?.average)
        val most = if (bin != null) bin.maximum else summary?.maximum
        highest.text = most?.let { UiText.format("최대 {0}", ProductLoadWords.value(metric, it)) }.orEmpty()
    }

    private fun compare(found: ProductResourceHistoryComparison?) {
        comparison.removeAllViews()
        if (found == null || found.current.metrics[metric] == null && found.previous.metrics[metric] == null) return
        val summary = found.previous.metrics[metric]
        fun pair(now: String, then: String) = UiText.format("{0}, 이전 {1}", now, then)
        fun amount(window: ProductResourceHistoryWindow) =
            window.metrics[metric]?.let { ProductSize.text(it.weightedSum.toLong()) } ?: "--"
        previous.showValue(if (summary == null) UiText.text("기록 없음") else UiText.format("평균 {0}, 최대 {1}",
            ProductLoadWords.value(metric, summary.average), ProductLoadWords.value(metric, summary.maximum)))
        coverage.showValue(pair(ProductLoadWords.coverage(found.current, metric), ProductLoadWords.coverage(found.previous, metric)))
        total.showValue(pair(amount(found.current), amount(found.previous)))
        listOf(previous, coverage, total).forEach { (it.parent as? android.view.ViewGroup)?.removeView(it) }
        comparison.addView(ui.panel(*listOfNotNull(previous, coverage, total.takeIf { metric.isDiskIO }).toTypedArray()))
        comparison.addView(ui.space(14))
    }

    private fun change(transform: (ProductResourceOptions) -> ProductResourceOptions) {
        if (applying) return
        try {
            ProductResourceMonitor.updateOptions(activity, transform(ProductResourceMonitor.options(activity)))
        } catch (error: IllegalStateException) {
            if (error.message != "unavailable") throw error
            ui.toast(UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."))
        }
        bind()
        load()
    }

    private fun bind() {
        val options = ProductResourceMonitor.options(activity)
        applying = true
        try {
            record.toggle?.isChecked = options.recordEnabled
            background.toggle?.isChecked = options.backgroundRecordEnabled
            background.toggle?.isEnabled = options.recordEnabled
        } finally { applying = false }
        listOf(background, interval, retention, capacity).forEach { ui.enabled(it, options.recordEnabled) }
        interval.showValue(UiText.format("{0}초", options.intervalSeconds))
        retention.showValue(UiText.format("{0}일", options.retentionDays))
        capacity.showValue(UiText.format("{0} MB", options.maximumBytes / MEGABYTE))
        val shown = ProductLoadWords.shown(options)
        chosen.showValue(UiText.format("{0}개 중 {1}개", ProductResourceMetric.entries.size, shown.size))
        if (tabsFor == shown) return
        tabsFor = shown
        metrics.removeAllViews()
        val visibility = if (shown.isEmpty()) GONE else VISIBLE
        listOf(figures, periods, comparison).forEach { it.visibility = visibility }
        if (visibility == GONE) return
        if (metric !in shown) metric = shown.first()
        metrics.addView(ui.tabs(shown.map(ProductLoadWords::label), shown.indexOf(metric)) { metric = shown[it]; show() })
        show()
    }

    private fun chooseInterval() {
        val values = listOf(1, 2, 5, 10, 30)
        ui.choices(UiText.text("갱신 주기"), values.map { UiText.format("{0}초", it) },
            values.indexOf(ProductResourceMonitor.options(activity).intervalSeconds)) { which -> change { it.copy(intervalSeconds = values[which]) } }
    }

    private fun chooseRetention() {
        val values = listOf(7, 30, 90)
        ui.choices(UiText.text("보관 기간"), values.map { UiText.format("{0}일", it) },
            values.indexOf(ProductResourceMonitor.options(activity).retentionDays)) { which -> change { it.copy(retentionDays = values[which]) } }
    }

    private fun chooseCapacity() {
        val values = listOf(16L, 32L, 64L)
        ui.choices(UiText.text("용량 상한"), values.map { UiText.format("{0} MB", it) },
            values.indexOf(ProductResourceMonitor.options(activity).maximumBytes / MEGABYTE)) { which ->
            change { it.copy(maximumBytes = values[which] * MEGABYTE) }
        }
    }

    private fun chooseMetrics() {
        fun shown() = ProductResourceMonitor.options(activity).visibleMetrics
        lateinit var rows: List<ProductRow>
        rows = ProductResourceMetric.entries.map { item ->
            ui.switchRow(ProductLoadWords.label(item), item in shown(), ProductLoadWords.detail(item)) { on ->
                if (applying) return@switchRow
                change { it.copy(visibleMetrics = if (on) it.visibleMetrics + item else it.visibleMetrics - item) }
                val now = shown()
                applying = true
                try { rows.zip(ProductResourceMetric.entries) { row, metric -> row.toggle?.isChecked = metric in now } } finally { applying = false }
            }
        }
        ui.sheet(UiText.text("항목 고르기"), content = ui.sheetRows(*rows.toTypedArray()),
            actions = listOf(ProductDialogAction(UiText.text("닫기"))))
    }

    private fun confirmClear() {
        ui.confirm(UiText.text("앱 부하 기록을 지울까요?"), UiText.text("측정 기록만 지워요. 받은 파일과 캐시는 그대로예요."),
            UiText.text("지우기"), danger = true, action = ::clear)
    }

    private fun clear() {
        ProductResourceMonitor.clearHistoryResult(app) { cleared ->
            if (!isAttachedToWindow || windowVisibility != VISIBLE || activity.isFinishing || activity.isDestroyed) return@clearHistoryResult
            if (cleared) {
                ui.toast(UiText.text("앱 부하 기록을 지웠어요"))
                load()
            } else ui.confirm(UiText.text("앱 부하 기록을 지우지 못했어요"),
                UiText.text("다시 시도해 주세요."), UiText.text("다시 시도"), action = ::clear)
        }
    }

    private companion object {
        const val MEGABYTE = 1_048_576L
        const val MINUTE = 60_000L
        var period = ProductResourcePeriod.DAY
        var metric = ProductResourceMetric.CPU
    }
}
