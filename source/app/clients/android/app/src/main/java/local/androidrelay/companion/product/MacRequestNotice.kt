package local.androidrelay.companion.product

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import local.androidrelay.companion.MainActivity
import local.androidrelay.companion.R
import local.androidrelay.companion.UiText
import local.androidrelay.companion.permissions.PermissionRequestRecord
import local.androidrelay.companion.permissions.PermissionRequestStatus
import local.androidrelay.companion.permissions.PhonePermissionRequests
import local.androidrelay.companion.relay.RelayConfigurationStore

internal class MacRequestNotices(
    private val post: (Notice) -> Unit,
    private val cancel: (Kind) -> Unit,
) {
    enum class Kind(val id: Int) { PERMISSION(5047), FILE(5048) }
    data class Waiting(val ticket: String, val remainingMillis: Long)
    data class Notice(val kind: Kind, val title: String, val detail: String, val timeoutMillis: Long, val alert: Boolean)
    private val shown = mutableMapOf<Kind, Set<String>>()

    fun update(kind: Kind, waiting: List<Waiting>, words: () -> Pair<String, String>) {
        val before = shown[kind].orEmpty()
        val now = waiting.map { it.ticket }.toSet()
        if (now == before) return
        shown[kind] = now
        if (now.isEmpty()) { cancel(kind); return }
        val (title, detail) = words()
        post(Notice(kind, title, detail, waiting.maxOf { it.remainingMillis }.coerceAtLeast(1), (now - before).isNotEmpty()))
    }

    fun permissions(records: List<PermissionRequestRecord>, nowEpochMillis: Long, inFront: Boolean = false, requester: (PermissionRequestRecord) -> String) {
        val unanswered = records.filter {
            it.snapshot.status == PermissionRequestStatus.PENDING && (!inFront || it.ticket in shown[Kind.PERMISSION].orEmpty())
        }
        update(Kind.PERMISSION, unanswered.map { Waiting(it.ticket, it.request.expiresAtEpochMilliseconds - nowEpochMillis) }) {
            checkNotNull(PermissionRequestPresentation.notice(unanswered, requester))
        }
    }

    fun files(pending: List<PhoneFilePickerInbox.Request>, nowElapsedMillis: Long) =
        update(Kind.FILE, pending.map { Waiting(it.ticket, it.expiresAtElapsedMillis - nowElapsedMillis) }) {
            UiText.text(PhoneFilePickerPrompt.TITLE) to UiText.text(PhoneFilePickerPrompt.NOTICE)
        }
}

object MacRequestNotice {
    private const val CHANNEL = "mac-requests"
    private const val FILE_REQUEST = "local.androidrelay.action.FILE_REQUEST"
    private const val LABEL = "Mac의 요청"
    private val main = Handler(Looper.getMainLooper())
    private var installed = false
    var inFront = false

    fun allowed(context: Context) = PhoneTapNotice.allowed(context, CHANNEL)

    @Synchronized fun install(context: Context) {
        if (installed) return
        installed = true
        val app = context.applicationContext
        val notices = MacRequestNotices(post = { show(app, it) }, cancel = {
            app.getSystemService(NotificationManager::class.java)?.cancel(it.id)
        })
        PhonePermissionRequests.addListener { rows ->
            notices.permissions(rows, System.currentTimeMillis(), inFront) { record ->
                PermissionRequestPresentation.peerName(record.owner,
                    runCatching { RelayConfigurationStore.loadProfiles(app) }.getOrDefault(emptyList()))
                    ?: UiText.text("확인되지 않은 Mac")
            }
        }
        val files = Runnable { notices.files(PhoneFilePickerRequests.pending(), SystemClock.elapsedRealtime()) }
        ProductSignals.addListener { main.removeCallbacks(files); main.post(files) }
    }

    private fun show(app: Context, notice: MacRequestNotices.Notice) {
        val target = when (notice.kind) {
            MacRequestNotices.Kind.PERMISSION -> ProductPermissionRequestActivity.intent(app).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
            MacRequestNotices.Kind.FILE -> Intent(FILE_REQUEST, null, app, MainActivity::class.java)
        }.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        PhoneTapNotice.post(app, notice.kind.id, CHANNEL, LABEL, target, notice.timeoutMillis) {
            setSmallIcon(R.drawable.product_notification).setContentTitle(notice.title).setContentText(notice.detail)
                .setOnlyAlertOnce(!notice.alert)
        }
    }
}
