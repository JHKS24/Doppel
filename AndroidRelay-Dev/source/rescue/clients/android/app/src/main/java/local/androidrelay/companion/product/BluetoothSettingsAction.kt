package local.androidrelay.companion.product

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import local.androidrelay.companion.UiText
import org.json.JSONObject

internal object BluetoothSettingsAction {
    fun intent(context: Context): Intent? = Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).takeIf { it.resolveActivity(context.packageManager) != null }
    fun request(context: Context): JSONObject {
        val target = intent(context) ?: return result("unavailable")
        val manager = context.getSystemService(NotificationManager::class.java)
        if ((Build.VERSION.SDK_INT >= 33 && !ProductDevice.granted(context, Manifest.permission.POST_NOTIFICATIONS)) ||
            !manager.areNotificationsEnabled()) return result("permission")
        val channel = "bluetooth-settings"
        manager.createNotificationChannel(NotificationChannel(channel,
            UiText.text("블루투스 설정"), NotificationManager.IMPORTANCE_DEFAULT))
        if (manager.getNotificationChannel(channel)?.importance == NotificationManager.IMPORTANCE_NONE) return result("permission")
        if (manager.activeNotifications.any { it.id == 5035 && it.tag == null }) return result("awaitingPhoneTap")
        val action = PendingIntent.getActivity(context, 5035, target, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(context, channel).setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle(UiText.text("이어폰 통화 설정 확인"))
            .setContentText(UiText.text("눌러서 블루투스 설정을 열고 이 이어폰의 통화를 켜 주세요."))
            .setContentIntent(action).setOnlyAlertOnce(true).setAutoCancel(true).setTimeoutAfter(60_000).build()
        return try { manager.notify(5035, notification); result("awaitingPhoneTap") }
        catch (_: SecurityException) { result("permission") }
    }
    private fun result(state: String) = JSONObject().put("state", state).put("confirmed", false)
}
