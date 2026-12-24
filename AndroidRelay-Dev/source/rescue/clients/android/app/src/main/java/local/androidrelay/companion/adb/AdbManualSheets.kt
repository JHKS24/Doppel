package local.androidrelay.companion.adb

import android.app.Activity
import android.app.Dialog
import android.content.Intent
import android.provider.Settings
import android.text.InputFilter
import android.text.InputType
import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction

internal class AdbManualSheets(private val activity: Activity, private val ui: ProductComponents) {
    private fun text(value: String) = UiText.text(value)

    fun help(reopen: () -> Unit) {
        lateinit var dialog: Dialog
        dialog = ui.sheet(text("연결 도움말"), content = ui.sheetRows(*AdbManualEntry.Help.values().map { choice ->
            ui.row(text(choice.label)) {
                dialog.dismiss()
                when (choice) {
                    AdbManualEntry.Help.MANUAL_PAIR -> pairing()
                    AdbManualEntry.Help.CONNECTION_PORT -> connection()
                    AdbManualEntry.Help.REOPEN_WIRELESS -> reopen()
                    AdbManualEntry.Help.NOTIFICATION_SETTINGS -> activity.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName))
                }
            }
        }.toTypedArray()))
    }

    private fun field(hintText: String, digits: Int) = ui.field(text(hintText)).apply {
        inputType = InputType.TYPE_CLASS_NUMBER
        filters = arrayOf(InputFilter.LengthFilter(digits))
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
    }

    private fun form(vararg fields: EditText, error: TextView) = ui.column().apply {
        fields.forEachIndexed { index, field ->
            addView(field, LinearLayout.LayoutParams(-1, -2).apply { if (index > 0) topMargin = ui.theme.dp(8) })
        }
        addView(error, LinearLayout.LayoutParams(-1, -2).apply { topMargin = ui.theme.dp(8) })
    }

    private fun showError(error: TextView, field: EditText, message: String) {
        error.text = text(message)
        error.visibility = View.VISIBLE
        field.requestFocus()
    }

    fun pairing() {
        val code = field("6자리 페어링 코드", 6)
        val pair = field("페어링 포트", 5)
        val connect = field("연결 포트 (비워 두면 자동)", 5)
        val error = ui.fieldError()
        val dialog = ui.sheet(text("페어링"), content = form(code, pair, connect, error = error), input = true, actions = listOf(
            ProductDialogAction(text("취소")),
            ProductDialogAction(text("연결"), ProductDialogAction.Role.PRIMARY, keepOpen = true) { shown ->
                val entry = AdbManualEntry.pairing(code.text.toString(), pair.text.toString(), connect.text.toString())
                    ?: return@ProductDialogAction showError(error, code, "코드와 포트를 확인해 주세요")
                if (OnDeviceAdb.pair(activity, entry.code, entry.pairPort, entry.connectPort) { success ->
                        if (success) activity.stopService(Intent(activity, AdbPairingService::class.java))
                    }) {
                    code.text.clear()
                    shown.dismiss()
                } else showError(error, code, AdbManualEntry.BUSY)
            },
        ))
        dialog.setOnDismissListener { code.text.clear() }
    }

    fun connection() {
        val port = field("무선 디버깅의 연결 포트", 5)
        val error = ui.fieldError()
        ui.sheet(text("연결 포트"), content = form(port, error = error), input = true, actions = listOf(
            ProductDialogAction(text("취소")),
            ProductDialogAction(text("연결"), ProductDialogAction.Role.PRIMARY, keepOpen = true) { shown ->
                val number = AdbManualEntry.port(port.text.toString())
                    ?: return@ProductDialogAction showError(error, port, "포트를 확인해 주세요")
                OnDeviceAdb.recover(activity, explicit = true, port = number)
                shown.dismiss()
            },
        ))
    }
}

internal object AdbManualEntry {
    enum class Help(val label: String) {
        MANUAL_PAIR("코드, 페어링 포트 직접 입력"),
        CONNECTION_PORT("연결 포트 입력"),
        REOPEN_WIRELESS("무선 디버깅 다시 열기"),
        NOTIFICATION_SETTINGS("알림 설정 열기"),
    }

    data class Pairing(val code: String, val pairPort: Int, val connectPort: Int)

    const val BUSY = "이전 ADB 연결 작업이 아직 끝나지 않았어요. 끝난 뒤 다시 눌러 주세요."

    fun pairing(code: String, pairPort: String, connectPort: String): Pairing? {
        val value = code.trim()
        val pair = pairPort.toIntOrNull()
        val connect = connectPort.takeIf { it.isNotBlank() }?.toIntOrNull() ?: 0
        if (!value.matches(Regex("[0-9]{6}")) || pair == null || pair !in 1..65535 || connect !in 0..65535) return null
        return Pairing(value, pair, connect)
    }

    fun port(value: String): Int? = value.toIntOrNull()?.takeIf { it in 1..65535 }
}
