package local.androidrelay.companion.product

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.ContactsContract
import android.provider.Settings
import local.androidrelay.companion.UiText
import org.json.JSONObject

internal object CallEditorPrompt {
    fun bluetooth(context: Context) = prompt(context, Intent(Settings.ACTION_BLUETOOTH_SETTINGS),
        5035, "bluetooth-settings", "블루투스 설정", android.R.drawable.stat_sys_data_bluetooth,
        "이어폰 통화 설정 확인", "눌러서 블루투스 설정을 열고 이 이어폰의 통화를 켜 주세요.")

    fun contact(context: Context, number: String): JSONObject {
        val target = Intent(Intent.ACTION_INSERT_OR_EDIT).setType(ContactsContract.Contacts.CONTENT_ITEM_TYPE)
            .putExtra(ContactsContract.Intents.Insert.PHONE, number)
        return prompt(context, target, 5046, "contact-editor", "연락처 추가", android.R.drawable.ic_menu_add,
            "연락처 추가", "눌러서 연락처 앱에서 번호를 확인하고 저장하세요.")
    }

    private fun prompt(context: Context, target: Intent, id: Int, channel: String, label: String,
                       icon: Int, title: String, detail: String): JSONObject {
        target.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (target.resolveActivity(context.packageManager) == null) return result("unavailable")
        val manager = context.getSystemService(NotificationManager::class.java)
        if ((Build.VERSION.SDK_INT >= 33 && !ProductDevice.granted(context, Manifest.permission.POST_NOTIFICATIONS)) ||
            !manager.areNotificationsEnabled()) return result("permission")
        manager.createNotificationChannel(NotificationChannel(channel,
            UiText.text(label), NotificationManager.IMPORTANCE_DEFAULT))
        if (manager.getNotificationChannel(channel)?.importance == NotificationManager.IMPORTANCE_NONE) return result("permission")
        if (id == 5035 && manager.activeNotifications.any { it.id == id && it.tag == null }) return result("awaitingPhoneTap")
        val action = PendingIntent.getActivity(context, id, target, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(context, channel).setSmallIcon(icon)
            .setContentTitle(UiText.text(title))
            .setContentText(UiText.text(detail))
            .setContentIntent(action).setOnlyAlertOnce(true).setAutoCancel(true).setTimeoutAfter(60_000).build()
        return try { manager.notify(id, notification); result("awaitingPhoneTap") }
        catch (_: SecurityException) { result("permission") }
    }
    private fun result(state: String) = JSONObject().put("state", state).put("confirmed", false)
}
