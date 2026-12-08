package local.androidrelay.companion.sharing

import android.app.Activity
import android.app.AlertDialog
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductSettings

internal object SharePausedNotice {
    fun whenConnected(activity: Activity, proceed: () -> Unit) {
        if (ProductSettings(activity).connected) { proceed(); return }
        AlertDialog.Builder(activity).setTitle(UiText.text("Mac 연결이 멈춰 있어요"))
            .setMessage(UiText.text("다시 연결하면 바로 보낼 수 있어요."))
            .setPositiveButton(UiText.text("다시 연결")) { _, _ ->
                val settings = ProductSettings(activity)
                runCatching { settings.resume() }
                if (settings.connected) proceed() else failed(activity)
            }
            .setNegativeButton(UiText.text("취소")) { _, _ -> activity.finish() }
            .setOnCancelListener { activity.finish() }.show()
    }

    private fun failed(activity: Activity) {
        if (activity.isFinishing || activity.isDestroyed) return
        AlertDialog.Builder(activity).setTitle(UiText.text("다시 연결하지 못했어요"))
            .setMessage(UiText.text("앱에서 연결을 확인한 뒤 다시 보내 주세요."))
            .setPositiveButton(UiText.text("확인")) { _, _ -> activity.finish() }
            .setOnCancelListener { activity.finish() }.show()
    }
}
