package local.androidrelay.companion.product

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.text.format.Formatter
import android.view.View
import android.widget.CompoundButton
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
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

    fun refresh(context: Context) = submit(context, null)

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

internal class ProductStorageSection(
    private val activity: Activity,
    private val ui: ProductComponents,
) : LinearLayout(activity) {
    private val total = ui.valueRow(UiText.text("전체 사용량"))
    private val cache = ui.valueRow(UiText.text("캐시"))
    private val limitRow: View
    private val autoToggle: CompoundButton
    private val autoRow: View
    private val retentionRow: View
    private val clearRow: View
    private val failure = ui.caption("").apply {
        setPadding(ui.theme.dp(8), ui.theme.dp(8), ui.theme.dp(8), 0)
        visibility = View.GONE
    }
    private var applying = false
    private val listener: () -> Unit = ::render

    init {
        orientation = VERTICAL
        limitRow = ui.settingsRow("settings", UiText.text("캐시 상한"), "--", action = { chooseLimit() })
        autoToggle = ui.toggle(true, UiText.text("자동 정리")) { value ->
            if (!applying) ProductStorageModel.change(activity) { ProductStorage.setAutomaticCleanup(it, value) }
        }
        autoRow = ui.settingsRow("settings", UiText.text("자동 정리"), "", autoToggle)
        retentionRow = ui.settingsRow("settings", UiText.text("보관 기간"), "--", action = { chooseRetention() })
        clearRow = ui.settingsRow("settings", UiText.text("캐시 지금 정리"), "--", action = { confirmClear() })
        addView(ui.group(null, total.first, cache.first, limitRow, autoRow, retentionRow, clearRow))
        addView(ui.caption(UiText.text("자동 정리와 상한은 다시 만들 수 있는 캐시에만 적용돼요. 받은 파일과 기록은 그대로예요.")).apply {
            setPadding(ui.theme.dp(8), ui.theme.dp(8), ui.theme.dp(8), 0)
        })
        addView(failure)
        render()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        ProductStorageModel.addListener(listener)
        render()
    }

    override fun onDetachedFromWindow() {
        ProductStorageModel.removeListener(listener)
        super.onDetachedFromWindow()
    }

    private fun TextView.showIfChanged(value: String) { if (text.toString() != value) text = value }

    private fun gigabytes(value: Long?): String = value?.let { String.format("%.2f GB", it / 1_073_741_824.0) } ?: "--"

    private fun bytes(value: Long?): String {
        if (value == null) return "--"
        val megabytes = value / 1_048_576.0
        return when {
            megabytes >= 1_024 -> String.format("%.2f GB", megabytes / 1_024)
            megabytes < 10 && value > 0 -> String.format("%.1f MB", megabytes)
            else -> String.format("%.0f MB", megabytes)
        }
    }

    private fun render() {
        val snapshot = ProductStorageModel.snapshot
        val busy = ProductStorageModel.busy
        total.second.showIfChanged(gigabytes(snapshot?.totalBytes))
        total.first.contentDescription = snapshot?.let {
            UiText.format("전체 사용량 {0}, 앱 {1}, 데이터 {2}", gigabytes(it.totalBytes), bytes(it.applicationBytes), bytes(it.dataBytes))
        }
        cache.second.showIfChanged(bytes(snapshot?.cacheBytes))
        ui.rowSubtitle(limitRow)?.showIfChanged(snapshot?.let { limitTitle(it.limitMiB) } ?: "--")
        ui.rowSubtitle(retentionRow)?.showIfChanged(snapshot?.let { UiText.format("{0}일", it.retentionDays) } ?: "--")
        ui.rowSubtitle(clearRow)?.showIfChanged(if (busy) UiText.text("확인 중") else bytes(snapshot?.cacheBytes))
        if (snapshot != null && autoToggle.isChecked != snapshot.automaticCleanup) {
            applying = true
            try { autoToggle.isChecked = snapshot.automaticCleanup } finally { applying = false }
        }
        val ready = snapshot != null && !busy
        for (row in listOf(limitRow, autoRow)) ui.enabled(row, ready)
        ui.enabled(clearRow, !busy)
        autoToggle.isEnabled = ready
        ui.enabled(retentionRow, ready && snapshot?.automaticCleanup == true)
        val problem = when {
            ProductStorageModel.failed -> UiText.text("저장하지 못했어요. 다시 시도해 주세요.")
            ProductStorageModel.readFailed && !busy -> UiText.text("사용량을 읽지 못했어요. 캐시 정리는 그대로 할 수 있어요.")
            else -> null
        }
        failure.showIfChanged(problem.orEmpty())
        failure.visibility = if (problem != null) View.VISIBLE else View.GONE
    }

    private fun limitTitle(mebibytes: Int) =
        if (mebibytes >= 1_024 && mebibytes % 1_024 == 0) "${mebibytes / 1_024} GB" else "$mebibytes MB"

    private fun chooseLimit() {
        val values = listOf(32, 64, 128, 256, 512, 1_024, 2_048)
        val labels = values.map(::limitTitle) + UiText.text("직접 입력")
        AlertDialog.Builder(activity).setTitle(UiText.text("캐시 상한")).setItems(labels.toTypedArray()) { _, which ->
            if (which < values.size) setLimit(values[which]) else inputLimit()
        }.setNegativeButton(UiText.text("취소"), null).show()
    }

    private fun inputLimit() {
        val field = EditText(activity).apply {
            inputType = InputType.TYPE_CLASS_NUMBER
            hint = UiText.text("MB, 16에서 16384")
            setSingleLine()
        }
        val dialog = AlertDialog.Builder(activity).setTitle(UiText.text("캐시 상한")).setView(field)
            .setNegativeButton(UiText.text("취소"), null).setPositiveButton(UiText.text("적용"), null).create()
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val value = field.text.toString().toIntOrNull()
                if (value == null || value !in 16..16_384) {
                    field.error = UiText.text("16에서 16384 사이로 입력해 주세요")
                } else { dialog.dismiss(); setLimit(value) }
            }
        }
        dialog.show()
    }

    private fun setLimit(value: Int) = ProductStorageModel.change(activity) { ProductStorage.setLimitMiB(it, value) }

    private fun chooseRetention() {
        val values = listOf(1, 7, 30, 90)
        val labels = values.map { UiText.format("{0}일", it) }
        AlertDialog.Builder(activity).setTitle(UiText.text("보관 기간")).setItems(labels.toTypedArray()) { _, which ->
            ProductStorageModel.change(activity) { ProductStorage.setRetentionDays(it, values[which]) }
        }.setNegativeButton(UiText.text("취소"), null).show()
    }

    private fun confirmClear() {
        AlertDialog.Builder(activity).setTitle(UiText.text("캐시를 정리할까요?"))
            .setMessage(UiText.text("미리보기와 아이콘 캐시만 지워요. 받은 파일과 기록은 그대로예요."))
            .setNegativeButton(UiText.text("취소"), null)
            .setPositiveButton(UiText.text("정리")) { _, _ -> ProductStorageModel.change(activity) { ProductStorage.clearCache(it) } }
            .show()
    }
}

