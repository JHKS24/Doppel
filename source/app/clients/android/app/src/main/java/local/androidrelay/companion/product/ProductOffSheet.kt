package local.androidrelay.companion.product

import android.app.Activity
import android.app.AlarmManager
import android.app.Dialog
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import java.util.Calendar

internal class ProductOffSheet(
    private val activity: Activity,
    private val ui: ProductComponents,
    private val onCancel: () -> Unit = {},
    private val turnOff: (Long) -> Unit = { PhoneOff.request(activity, it) },
) {
    private val theme = ui.theme
    private var shown: Dialog? = null
    private var minutes = HOURS
    val place: Int? get() = minutes.takeIf { shown?.isShowing == true }

    fun show(place: Int = HOURS) {
        if (place != HOURS) { clock(place / 60, place % 60); return }
        val hours = listOf(1, 3, 8)
        val content = ui.column().apply {
            clipToPadding = false
            addView(ui.actionRow(*hours.map { hour -> tile(hour) }.toTypedArray()), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(4) })
            addView(ui.sheetRows(
                ui.row(UiText.text("시간 정하기"), action = { shown?.dismiss(); clock() }),
                ui.row(UiText.text("직접 켤 때까지"), mark = ProductMark.NONE, action = { finish(PhoneOff.UNTIL_TURNED_ON) }),
            ).apply { (layoutParams as LinearLayout.LayoutParams).topMargin = theme.dp(10) })
        }
        val warning = if (PhoneOff.exactAllowed(activity.getSystemService(AlarmManager::class.java))) null
            else UiText.text("정확한 알람을 허용하지 않아 정한 시각보다 늦게 켜질 수 있어요.")
        shown = ui.sheet(UiText.format("{0}을 얼마 동안 끌까요?", ProductName.app), line = warning, content = content, onCancel = onCancel)
    }

    fun dismiss() {
        shown?.setOnCancelListener(null)
        shown?.dismiss()
        shown = null
    }

    private fun tile(hours: Int): View = ui.column().apply {
        gravity = Gravity.CENTER
        minimumHeight = theme.dp(84)
        isFocusable = true
        background = theme.ripple(theme.tile, 14)
        setPadding(theme.dp(8), theme.dp(8), theme.dp(8), theme.dp(8))
        contentDescription = UiText.format("{0}시간", hours)
        setOnClickListener { finish(System.currentTimeMillis() + hours * HOUR_MS) }
        accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.className = "android.widget.Button"
            }
        }
        addView(ui.figure(hours.toString()), LinearLayout.LayoutParams(-2, -2))
        addView(ui.line(if (hours == 1) UiText.text("시간", "one") else UiText.text("시간")), LinearLayout.LayoutParams(-2, -2))
    }

    private fun clock() {
        val start = Calendar.getInstance().apply {
            add(Calendar.HOUR_OF_DAY, 1)
            val minute = get(Calendar.MINUTE)
            set(Calendar.MINUTE, if (minute == 0) 0 else if (minute <= 30) 30 else 0)
            if (minute > 30) add(Calendar.HOUR_OF_DAY, 1)
        }
        clock(start.get(Calendar.HOUR_OF_DAY), start.get(Calendar.MINUTE))
    }

    private fun clock(startHour: Int, startMinute: Int) {
        minutes = startHour * 60 + startMinute
        val start = Calendar.getInstance().apply { set(Calendar.HOUR_OF_DAY, startHour); set(Calendar.MINUTE, startMinute) }
        shown = ui.time(UiText.format("{0}을 언제 다시 켤까요?", ProductName.app), start, UiText.text("끄기"), onCancel = onCancel,
            moved = { hour, minute -> minutes = hour * 60 + minute }) { hour, minute ->
            turnOff(PhoneOff.untilClock(System.currentTimeMillis(), hour, minute))
        }
    }

    private fun finish(until: Long) {
        shown?.dismiss()
        turnOff(until)
    }

    companion object {
        const val HOURS = -1
        private const val HOUR_MS = 3_600_000L
    }
}
