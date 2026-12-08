package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.app.AlertDialog
import android.app.TimePickerDialog
import android.os.Bundle
import java.util.Calendar

class PhoneOffActivity : local.androidrelay.companion.LocalizedActivity() {
    private var dialog: android.app.Dialog? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (ProductSettings(this).off) {
            android.widget.Toast.makeText(this, PhoneOff.noticeText(this, ProductSettings(this).offUntil), android.widget.Toast.LENGTH_LONG).show()
            finish()
            return
        }
        choose()
    }

    private fun choose() {
        val hours = listOf(1, 3, 8)
        val labels = hours.map { UiText.format("{0}시간", it) } + UiText.text("시간 정하기") + UiText.text("직접 켤 때까지")
        dialog = AlertDialog.Builder(this)
            .setTitle(UiText.format("{0} 얼마 동안 끌까요?", ProductName.app))
            .setItems(labels.toTypedArray()) { _, index ->
                val now = System.currentTimeMillis()
                when (index) {
                    in hours.indices -> turnOff(now + hours[index] * 3_600_000L)
                    hours.size -> pickClock()
                    else -> turnOff(PhoneOff.UNTIL_TURNED_ON)
                }
            }
            .setNegativeButton(UiText.text("취소")) { _, _ -> finish() }
            .setOnCancelListener { finish() }
            .show()
    }

    private fun pickClock() {
        val start = Calendar.getInstance().apply {
            add(Calendar.HOUR_OF_DAY, 1)
            val minute = get(Calendar.MINUTE)
            set(Calendar.MINUTE, if (minute == 0) 0 else if (minute <= 30) 30 else 0)
            if (minute > 30) add(Calendar.HOUR_OF_DAY, 1)
        }
        dialog = TimePickerDialog(this, { _, hour, minute ->
            turnOff(PhoneOff.untilClock(System.currentTimeMillis(), hour, minute))
        }, start.get(Calendar.HOUR_OF_DAY), start.get(Calendar.MINUTE), android.text.format.DateFormat.is24HourFormat(this)).apply {
            setTitle(UiText.text("언제 다시 켤까요?"))
            setOnCancelListener { finish() }
            show()
        }
    }

    private fun turnOff(until: Long) {
        PhoneOff.request(this, until)
        finish()
    }

    override fun onDestroy() {
        dialog?.setOnCancelListener(null)
        dialog?.dismiss()
        dialog = null
        super.onDestroy()
    }
}
