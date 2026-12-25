package local.androidrelay.companion.product.v4

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import local.androidrelay.companion.R
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.AppEntry
import local.androidrelay.companion.product.DoppAlert

internal data class HelperDebugChange(
    val operationId: String,
    val setting: String,
    val turnedOn: Boolean,
    val byMac: Boolean,
    val reason: String?,
    val canUndo: Boolean,
)

internal object V4HelperNotice {
    const val CHANNEL = "helper-changes"
    const val ACTION_UNDO = "local.androidrelay.action.HELPER_UNDO"
    const val ACTION_KEEP = "local.androidrelay.action.HELPER_KEEP"
    const val EXTRA_OPERATION = "operationId"
    private const val ID = 5101

    @Volatile var undo: ((Context, String, (HelperOperationUndo?) -> Unit) -> Unit)? = null

    fun title(change: HelperDebugChange): String = UiText.format(when {
        change.byMac && change.turnedOn -> "Mac Dopp이 ‘{0}’ 설정을 켰어요"
        change.byMac -> "Mac Dopp이 ‘{0}’ 설정을 껐어요"
        change.turnedOn -> "Dopp이 ‘{0}’ 설정을 켰어요"
        else -> "Dopp이 ‘{0}’ 설정을 껐어요"
    }, change.setting)

    fun text(change: HelperDebugChange): String {
        val follow = UiText.text(if (change.turnedOn) "은행 앱이 안 열리면 되돌려요." else "Mac과 연결이 안 되면 되돌려요.")
        return listOfNotNull(change.reason?.takeIf { it.isNotBlank() }, if (change.canUndo) follow else null).joinToString(" ")
    }

    fun post(context: Context, change: HelperDebugChange) {
        val (manager, channel) = DoppAlert.channel(context, ring = false) ?: return
        val builder = Notification.Builder(context, channel)
            .setSmallIcon(R.drawable.product_notification)
            .setContentTitle(title(change))
            .setContentText(text(change))
            .setStyle(Notification.BigTextStyle().bigText(text(change)))
            .setCategory(Notification.CATEGORY_STATUS)
            .setAutoCancel(true)
        builder.setContentIntent(AppEntry.open(context, ID))
        if (change.canUndo) builder.addAction(undoing(context, change.operationId, "되돌리기"))
        builder.addAction(keeping(context, change.operationId))
        runCatching { manager.notify(change.operationId, ID, builder.build()) }
    }

    private fun action(context: Context, operationId: String, name: String, label: String, code: Int) = Notification.Action.Builder(null, UiText.text(label),
        PendingIntent.getBroadcast(context, operationId.hashCode() * 4 + code,
            Intent(name).setClass(context, HelperNoticeReceiver::class.java).putExtra(EXTRA_OPERATION, operationId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)).build()

    private fun undoing(context: Context, operationId: String, label: String) = action(context, operationId, ACTION_UNDO, label, 1)

    private fun keeping(context: Context, operationId: String) = action(context, operationId, ACTION_KEEP, "그대로 두기", 2)

    fun undo(context: Context, operationId: String, finished: () -> Unit) {
        val manager = context.getSystemService(NotificationManager::class.java)
        val shown = manager?.activeNotifications?.firstOrNull { it.tag == operationId && it.id == ID }?.notification
        fun say(text: String, vararg actions: Notification.Action) {
            if (shown == null) return
            runCatching {
                manager.notify(operationId, ID, Notification.Builder.recoverBuilder(context, shown).setOnlyAlertOnce(true).setContentText(text)
                    .setStyle(Notification.BigTextStyle().bigText(text)).setActions(*actions).build())
            }
        }
        fun ended(result: HelperOperationUndo?) {
            when (result) {
                null -> clear(context, operationId)
                HelperOperationUndo.Working -> Unit
                is HelperOperationUndo.Failed -> say(result.failure.orEmpty(), undoing(context, operationId, "되돌리기 다시 시도"), keeping(context, operationId))
            }
            finished()
        }
        val run = undo ?: return ended(HelperOperationUndo.Failed(HelperApplyProblem.FAILED))
        say(UiText.text("되돌리는 중"))
        run(context, operationId, ::ended)
    }

    fun clear(context: Context, operationId: String) {
        context.getSystemService(NotificationManager::class.java)?.cancel(operationId, ID)
    }

    const val CARD_CHANNEL = "helper-card"
    const val ACTION_OPEN_CARD = "local.androidrelay.action.HELPER_CARD"
    const val EXTRA_CARD = "cardId"
    private const val CARD_ID = 5103

    fun postCard(context: Context, cardId: String, command: Boolean) {
        val (manager, channel) = DoppAlert.channel(context, ring = false) ?: return
        val icon = R.drawable.product_notification
        val hidden = Notification.Builder(context, channel).setSmallIcon(icon).setContentTitle(UiText.text("Dopp")).build()
        val title = UiText.text(if (command) "Dopp이 명령을 실행해도 되는지 물어요" else "Dopp이 잠시 멈췄어요")
        val text = UiText.text(if (command) "열어서 명령을 보고 실행할지 정해 주세요." else "열어서 Dopp이 한 일을 보고 계속할지 정해 주세요.")
        val builder = Notification.Builder(context, channel)
            .setSmallIcon(icon)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(hidden)
            .setAutoCancel(true)
        builder.setContentIntent(AppEntry.open(context, CARD_ID, ACTION_OPEN_CARD, extra = EXTRA_CARD to cardId))
        runCatching { manager.notify(CARD_ID, builder.build()) }
    }

    fun clearCard(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(CARD_ID)
    }

    fun takeCardIntent(intent: Intent?) {
        if (intent?.action != ACTION_OPEN_CARD) return
        HelperScreenModel.openedCard = intent.getStringExtra(EXTRA_CARD) ?: ""
        intent.action = null
    }

    const val KEY_CHANNEL = "helper-key"
    private const val KEY_ID = 5102

    fun postKeyOffer(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(NotificationChannel(KEY_CHANNEL, UiText.text("OpenAI 키 받기"), NotificationManager.IMPORTANCE_HIGH))
        val icon = R.drawable.product_notification
        val hidden = Notification.Builder(context, KEY_CHANNEL).setSmallIcon(icon).setContentTitle(UiText.text("Dopp")).build()
        val builder = Notification.Builder(context, KEY_CHANNEL)
            .setSmallIcon(icon)
            .setContentTitle(UiText.text("Mac에서 OpenAI 키를 보냈어요"))
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(hidden)
            .setAutoCancel(true)
        builder.setContentIntent(AppEntry.open(context, KEY_ID))
        runCatching { manager.notify(KEY_ID, builder.build()) }
    }

    fun clearKeyOffer(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(KEY_ID)
    }
}

class HelperNoticeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val operation = intent.getStringExtra(V4HelperNotice.EXTRA_OPERATION) ?: return
        if (intent.action != V4HelperNotice.ACTION_UNDO) {
            V4HelperNotice.clear(context, operation)
            return
        }
        val pending = goAsync()
        V4HelperNotice.undo(context, operation) { pending.finish() }
    }
}
