package local.androidrelay.companion.sharing

import android.app.Activity
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductConnectionActions
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductSettings

internal object SharePausedNotice {
    fun whenConnected(activity: Activity, closed: () -> Unit = activity::finish, proceed: () -> Unit) {
        if (ProductSettings(activity).connected) { proceed(); return }
        ProductComponents(activity).confirm(title(activity), UiText.text("다시 연결하면 바로 보낼 수 있어요."),
            UiText.text("다시 연결"), onCancel = closed) {
            val settings = ProductSettings(activity)
            runCatching { settings.resume() }
            if (settings.connected) proceed() else failed(activity, closed)
        }
    }

    private fun title(activity: Activity): String {
        val settings = ProductSettings(activity)
        return title(ProductConnectionActions.state(settings.connectionEnabled, settings.pausedUntil, System.currentTimeMillis(), offUntilMs = settings.offUntil))
    }

    fun title(state: ProductConnectionActions.State): String = UiText.text(when (state) {
        ProductConnectionActions.State.DISCONNECTED -> "Mac 연결을 끊어 두었어요"
        ProductConnectionActions.State.OFF -> "Mac 연결을 꺼 두었어요"
        else -> "Mac 연결을 잠시 멈췄어요"
    })

    private fun failed(activity: Activity, closed: () -> Unit) {
        if (activity.isFinishing || activity.isDestroyed) return
        ProductComponents(activity).help(UiText.text("다시 연결하지 못했어요"),
            UiText.text("앱에서 연결을 확인한 뒤 다시 보내 주세요."), closed = closed)
    }
}
