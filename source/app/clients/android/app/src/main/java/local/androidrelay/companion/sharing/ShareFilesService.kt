package local.androidrelay.companion.sharing

import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder
import android.widget.Toast
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.send.Sending
import local.androidrelay.companion.product.v4.V4PhotoBatches

class ShareFilesService : Service() {
    private val orders = HashSet<String>()
    private var latest = 0
    private val moved: () -> Unit = { stopWhenDone() }

    override fun onCreate() {
        super.onCreate()
        Sending.watch(moved)
    }

    override fun onDestroy() {
        Sending.unwatch(moved)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        latest = startId
        val request = ShareFileRequest.read(intent)
        if (request != null) V4PhotoBatches.share(applicationContext, request) { done ->
            val outcome = ShareFileOutcome(done.summary.sentIDs.size, done.summary.failed.size, done.summary.firstError, done.summary.waiting)
            show(applicationContext, outcome.line(ShareFilePreparation.connected(request.mac)))
        }?.let(orders::add)
        stopWhenDone()
        return START_NOT_STICKY
    }

    private fun stopWhenDone() {
        orders.removeAll { !V4PhotoBatches.unread(it) }
        if (orders.isEmpty()) stopSelf(latest)
    }

    internal companion object {
        private var shown: Toast? = null

        fun start(context: Context, request: ShareFileRequest) = try {
            checkNotNull(context.startService(request.into(Intent(context, ShareFilesService::class.java), UiText.text("공유 파일"))))
            show(context.applicationContext, UiText.text(ShareFilePreparation.STARTED), preparing = true)
        } catch (error: RuntimeException) {
            show(context.applicationContext, ShareFileProblems.message(ShareFileProblems.classify(error, null)))
        }

        private fun show(application: Context, line: String, preparing: Boolean = false) {
            shown?.cancel()
            val toast = Toast.makeText(application, line, Toast.LENGTH_LONG)
            shown = toast.takeIf { preparing }
            toast.show()
        }
    }
}
