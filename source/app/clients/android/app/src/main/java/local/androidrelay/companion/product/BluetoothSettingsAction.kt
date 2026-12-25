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
        5035, "bluetooth-settings", "Bluetooth 설정", android.R.drawable.stat_sys_data_bluetooth,
        "이어폰 통화 설정 확인", "눌러서 Bluetooth 설정을 열고 이 이어폰의 통화를 켜 주세요.")

    private const val CONTACTS = 5_046_000

    fun contact(context: Context, number: String): JSONObject {
        val target = Intent(Intent.ACTION_INSERT_OR_EDIT).setType(ContactsContract.Contacts.CONTENT_ITEM_TYPE)
            .setIdentifier(java.util.UUID.nameUUIDFromBytes(number.toByteArray()).toString())
            .putExtra(ContactsContract.Intents.Insert.PHONE, number)
        return prompt(context, target, CONTACTS, "contact-editor", "연락처 추가", android.R.drawable.ic_menu_add,
            "연락처 추가", "눌러서 연락처 앱에서 번호를 확인하고 저장해 주세요.")
    }

    private fun prompt(context: Context, target: Intent, id: Int, channel: String, label: String,
                       icon: Int, title: String, detail: String): JSONObject {
        if (target.resolveActivity(context.packageManager) == null) return result("unavailable")
        val manager = context.getSystemService(NotificationManager::class.java)
        if (id == 5035 && PhoneTapNotice.allowed(context, channel) &&
            manager.activeNotifications.any { it.id == id && it.tag == null }) return result("awaitingPhoneTap")
        return result(if (PhoneTapNotice.post(context, id, channel, label, target, 60_000) {
            setSmallIcon(icon).setContentTitle(UiText.text(title)).setContentText(UiText.text(detail))
                .setOnlyAlertOnce(true).setAutoCancel(true)
        }) "awaitingPhoneTap" else "permission")
    }
    private fun result(state: String) = JSONObject().put("state", state).put("confirmed", false)
}

internal object PhoneTapNotice {
    fun allowed(context: Context, channel: String): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return false
        return (Build.VERSION.SDK_INT < 33 || ProductDevice.granted(context, Manifest.permission.POST_NOTIFICATIONS)) &&
            manager.areNotificationsEnabled() &&
            manager.getNotificationChannel(channel)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    fun post(context: Context, id: Int, channel: String, label: String, target: Intent, timeoutMillis: Long,
             fill: Notification.Builder.() -> Unit): Boolean {
        if (!allowed(context, channel)) return false
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(channel,
            UiText.text(label), NotificationManager.IMPORTANCE_DEFAULT))
        val action = PendingIntent.getActivity(context, id, target.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return try {
            manager.notify(target.identifier, id, Notification.Builder(context, channel).setContentIntent(action).setTimeoutAfter(timeoutMillis)
                .apply(fill).build())
            true
        } catch (_: SecurityException) { false }
    }
}
