package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.widget.Toast
import local.androidrelay.companion.adb.ConnectionDebugging
import local.androidrelay.companion.adb.ConnectionDebuggingPolicy
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.relay.RelayConfigurationStore

class ConnectionActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val settings = ProductSettings(context)
        when (intent.action) {
            DEBUG_WIRELESS_ON, DEBUG_WIRELESS_OFF, DEBUG_USB_ON, DEBUG_USB_OFF, DEBUG_ALL_ON, DEBUG_ALL_OFF -> {
                val enabled = intent.action in setOf(DEBUG_WIRELESS_ON, DEBUG_USB_ON, DEBUG_ALL_ON)
                val scope = when (intent.action) {
                    DEBUG_WIRELESS_ON, DEBUG_WIRELESS_OFF -> ConnectionDebugging.Scope.WIRELESS
                    DEBUG_USB_ON, DEBUG_USB_OFF -> ConnectionDebugging.Scope.USB
                    else -> ConnectionDebugging.Scope.ALL
                }
                val pending = goAsync()
                fun failed(words: String) = android.os.Handler(android.os.Looper.getMainLooper()).post {
                    Toast.makeText(context, UiText.text(words), Toast.LENGTH_LONG).show()
                }
                if (!ConnectionDebugging.request(context, enabled, scope) { result ->
                    try {
                        val missed = ("adb_wifi_enabled" in scope.settings && result["wirelessEnabled"] != enabled) ||
                            ("adb_enabled" in scope.settings && result["usbEnabled"] != enabled)
                        if (result["superseded"] != true && missed) failed(ConnectionDebuggingPolicy.failureWords(result))
                        local.androidrelay.companion.QuickShareNotificationActions.refreshStandalone(context)
                    } finally { pending.finish() }
                }) { failed(ConnectionDebuggingPolicy.PERMISSION_WORDS); pending.finish() }
            }
            CLIPBOARD_RECEIVE -> receiveClipboard(context, settings)
            TURN_ON -> runCatching {
                if (settings.off) settings.turnOn() else local.androidrelay.companion.relay.RelayStartupCoordinator.restore(context)
                local.androidrelay.companion.QuickShareNotificationActions.clearDisconnected(context)
            }.onFailure {
                Toast.makeText(context, UiText.text("연결을 시작하지 못했어요. 앱에서 연결 상태를 확인해 주세요."), Toast.LENGTH_LONG).show()
            }
            DISCONNECT -> settings.disconnect()
            CONNECT -> runCatching {
                settings.resume()
                if (!settings.mobileDataEnabled || RelayConfigurationStore.load(context) == null) {
                    context.startForegroundService(Intent(context, ProductConnectionService::class.java))
                }
            }.onFailure {
                settings.disconnect()
                Toast.makeText(context, UiText.text("연결을 시작하지 못했어요. 앱에서 연결 상태를 확인해 주세요."), Toast.LENGTH_LONG).show()
            }
        }
    }

    private fun receiveClipboard(context: Context, settings: ProductSettings) {
        fun toast(text: String) = Toast.makeText(context, text, Toast.LENGTH_SHORT).show()
        if (!settings.enabled("clipboard")) { toast(UiText.text("클립보드 공유를 먼저 켜 주세요.")); return }
        MacControlClient.quickControlsBlocker?.let { toast(it); return }
        val pending = goAsync()
        MacControlClient.pullClipboard { reply ->
            try { toast(MacControlClient.quickControlsFailure(reply) ?: UiText.text("Mac 클립보드를 받았어요")) }
            finally { pending.finish() }
        }
    }

    companion object {
        const val DEBUG_WIRELESS_ON = "local.androidrelay.action.DEBUG_WIRELESS_ON"
        const val DEBUG_WIRELESS_OFF = "local.androidrelay.action.DEBUG_WIRELESS_OFF"
        const val DEBUG_USB_ON = "local.androidrelay.action.DEBUG_USB_ON"
        const val DEBUG_USB_OFF = "local.androidrelay.action.DEBUG_USB_OFF"
        const val DEBUG_ALL_ON = "local.androidrelay.action.DEBUG_ALL_ON"
        const val DEBUG_ALL_OFF = "local.androidrelay.action.DEBUG_ALL_OFF"
        const val CLIPBOARD_RECEIVE = "local.androidrelay.action.CLIPBOARD_RECEIVE"
        const val TURN_ON = "local.androidrelay.action.TURN_ON"
        const val CONNECT = "local.androidrelay.action.CONNECT"
        const val DISCONNECT = "local.androidrelay.action.DISCONNECT"
    }
}
