package local.androidrelay.companion.product

import android.text.format.DateFormat
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.floor
import kotlin.math.log10
import kotlin.math.pow
import local.androidrelay.companion.UiText

internal object ProductLoadWords {
    fun label(metric: ProductResourceMetric) = when (metric) {
        ProductResourceMetric.CPU -> "CPU"
        ProductResourceMetric.MEMORY -> UiText.text("메모리")
        ProductResourceMetric.GPU -> "GPU"
        ProductResourceMetric.CPU_POWER -> UiText.text("CPU 전력(추정)")
        ProductResourceMetric.DISK_READ -> UiText.text("디스크 읽기")
        ProductResourceMetric.DISK_WRITE -> UiText.text("디스크 쓰기")
    }

    fun detail(metric: ProductResourceMetric) = if (metric.isDiskIO) UiText.text("측정한 구간만 더해요") else ""

    fun shown(options: ProductResourceOptions): List<ProductResourceMetric> =
        ProductResourceMetric.entries.filter { it in options.visibleMetrics }

    fun value(metric: ProductResourceMetric, value: Double?): String = when {
        value == null -> "--"
        metric == ProductResourceMetric.MEMORY -> ProductSize.text(value.toLong())
        metric == ProductResourceMetric.CPU_POWER -> String.format("%.2f W", value)
        metric.isDiskIO -> ProductSize.text(value.toLong()) + "/s"
        else -> String.format("%.1f%%", value)
    }

    fun reason(metric: ProductResourceMetric, codes: Map<String, String>): String? {
        val code = codes[metric.wire]?.takeIf { it.isNotEmpty() } ?: return null
        return when (code) {
            "app_gpu_unavailable" -> UiText.text("앱 GPU 사용량을 읽지 못했어요")
            "app_energy_unavailable", "cpu_energy_unavailable" -> UiText.text("앱 전력 사용량을 읽지 못했어요")
            "app_disk_io_unavailable" -> UiText.text("앱 디스크 읽기/쓰기 사용량을 읽지 못했어요")
            else -> UiText.text("값을 읽지 못했어요")
        }
    }

    fun problem(metric: ProductResourceMetric, comparison: ProductResourceHistoryComparison, recording: Boolean): String? {
        val current = comparison.current
        val previous = comparison.previous
        val measured = sequenceOf(current, previous).any { window ->
            window.barSummaries[metric]?.any { it?.average != null } == true ||
                window.points.any { it.metrics[metric]?.average != null }
        }
        val reason = reason(metric, current.unsupportedReasons) ?: reason(metric, previous.unsupportedReasons)
        return when {
            comparison.unavailableReason != null -> UiText.text(if (measured) "일부 기록을 읽지 못했어요" else "기록을 읽지 못했어요")
            !measured && metric == ProductResourceMetric.GPU -> reason ?: UiText.text(if (recording) "앱 GPU 사용량을 읽지 못했어요" else "기록을 켜면 여기에 보여요.")
            !measured && metric == ProductResourceMetric.CPU_POWER -> reason ?: UiText.text(if (recording) "앱 전력 사용량을 읽지 못했어요" else "기록을 켜면 여기에 보여요.")
            !measured -> UiText.text(if (recording) "이 기간에는 기록이 없어요" else "기록을 켜면 여기에 보여요.")
            !current.canCompare(metric, previous) -> UiText.text("측정 기준이 달라 평균을 비교할 수 없어요")
            else -> reason.takeIf { metric.isDiskIO }
        }
    }

    fun coverage(window: ProductResourceHistoryWindow, metric: ProductResourceMetric): String {
        val seconds = (window.endMillis - window.startMillis) / 1000.0
        val summary = window.metrics[metric]
        if (summary == null || seconds <= 0) return "--"
        return String.format("%.0f%%", (summary.coverageSeconds / seconds * 100).coerceIn(0.0, 100.0))
    }

    fun moment(period: ProductResourcePeriod, at: Long, twentyFour: Boolean): String {
        val locale = Locale.forLanguageTag(UiText.language)
        val time = if (twentyFour) "Hm" else "hm"
        val pattern = DateFormat.getBestDateTimePattern(locale, if (period == ProductResourcePeriod.DAY) time else "MMMd")
        return SimpleDateFormat(pattern, locale).format(Date(at))
    }

    fun name(period: ProductResourcePeriod, bin: ProductLoadBin, twentyFour: Boolean) =
        moment(period, if (period == ProductResourcePeriod.DAY) bin.start else bin.end - 1, twentyFour)

    fun ceiling(metric: ProductResourceMetric, highest: Double): Double {
        if (highest <= 0) return 1.0
        val unit = if (metric != ProductResourceMetric.MEMORY && !metric.isDiskIO) 1.0
            else generateSequence(1.0) { it * 1000 }.takeWhile { it <= highest }.lastOrNull() ?: 1.0
        val scaled = highest / unit
        val step = 10.0.pow(floor(log10(scaled)))
        return listOf(1.0, 2.0, 2.5, 5.0, 10.0).map { it * step }.first { it >= scaled * .999 } * unit
    }
}

internal class ProductLoadBin(val start: Long, val end: Long, private val summary: ProductResourceMetricSummary?) {
    val average get() = summary?.average
    val maximum get() = summary?.maximum

    companion object {
        fun count(period: ProductResourcePeriod) = if (period == ProductResourcePeriod.DAY) 24 else period.days

        fun summaries(window: ProductResourceHistoryWindow, metric: ProductResourceMetric, count: Int): List<ProductResourceMetricSummary?> {
            val span = (window.endMillis - window.startMillis).coerceAtLeast(1)
            val merged = arrayOfNulls<ProductResourceMetricSummary>(count)
            val identities = arrayOfNulls<String>(count)
            window.points.forEach { point ->
                val part = point.metrics[metric] ?: return@forEach
                val middle = (point.startMillis + point.endMillis) / 2 - window.startMillis
                val index = (middle * count / span).toInt().coerceIn(0, count - 1)
                val identity = point.measurementIdentity ?: "legacy:" + point.segment
                if (identities[index] == null) {
                    identities[index] = identity
                    merged[index] = part
                } else merged[index] = if (identities[index] == identity) merged[index]?.merge(part) else null
            }
            return merged.asList()
        }

        fun of(window: ProductResourceHistoryWindow, metric: ProductResourceMetric, count: Int): List<ProductLoadBin> {
            val span = (window.endMillis - window.startMillis).coerceAtLeast(1)
            val merged = window.barSummaries[metric]?.takeIf { it.size == count } ?: summaries(window, metric, count)
            return merged.mapIndexed { index, summary ->
                ProductLoadBin(window.startMillis + span * index / count, window.startMillis + span * (index + 1) / count, summary)
            }
        }
    }
}
