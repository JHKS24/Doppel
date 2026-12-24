package local.androidrelay.companion.product

import android.app.Activity
import android.os.Build
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.adb.adbSetupState
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayRuntimeState

internal object ProductDiagnostics {
    fun words(activity: Activity, settings: ProductSettings, copied: Boolean = false) = buildString {
        appendLine("${ProductName.app} / product-v1")
        appendLine("App version: ${if (copied) ProductAppVersion.diagnostic(activity) else ProductAppVersion.label(activity)}")
        appendLine("Android ${Build.VERSION.RELEASE}")
        appendLine("ADB protected provider / ${if (settings.connected) "enabled" else "paused"}")
        val adb = adbSetupState(activity)
        appendLine("Wireless debugging: ${if (adb.wireless) "on" else "off"}; pairing saved: ${adb.paired}; last failure: ${adb.failure.ifEmpty { "none" }}")
        appendLine("Notification listener: ${RelayNotificationListenerService.isConnected()}")
        appendLine("Features: ${ProductSettings.FEATURES.filter(settings::enabled).joinToString()}")
        appendLine("Mobile data: ${settings.mobileDataEnabled}; Direct=${RelayRuntimeState.isConnected}; configured=${RelayConfigurationStore.load(activity) != null}")
    }
}

internal class ProductDiagnosticsPage(activity: Activity, settings: ProductSettings, ui: ProductComponents, copy: (String) -> Unit) : LinearLayout(activity) {
    init {
        orientation = VERTICAL
        val all = { ProductDiagnostics.words(activity, settings, copied = true).trim() }
        addView(ui.panel(
            ui.row(UiText.text("진단 정보 보기"), action = {
                val words = ProductDiagnostics.words(activity, settings).trim()
                ui.sheet(UiText.text("진단 정보"), content = ui.selectable(ui.text(words, ProductType.VALUE)), actions = listOf(
                    ProductDialogAction(UiText.text("닫기")),
                    ProductDialogAction(UiText.text("복사"), ProductDialogAction.Role.PRIMARY) { copy(all()); said(ui) }))
            }),
            ui.row(UiText.text("진단 정보 복사"), mark = ProductMark.NONE, action = { copy(all()); said(ui) }),
        ))
        addView(ui.note(UiText.text("버전, 연결 상태, 켜 둔 기능을 담아요. 알림이나 문자 내용은 들어가지 않아요.")))
    }

    private fun said(ui: ProductComponents) = ui.toast(UiText.text("진단 정보를 복사했어요."))
}
