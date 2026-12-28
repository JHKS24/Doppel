package local.androidrelay.companion.product.v4

import android.app.Activity
import android.net.Uri
import android.os.Handler
import android.os.Looper
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductAccess
import local.androidrelay.companion.product.TransferFailure
import local.androidrelay.companion.product.send.SendLine
import local.androidrelay.companion.product.send.Sending
import local.androidrelay.companion.sharing.ShareFileProblem
import local.androidrelay.companion.sharing.ShareFileProblems

internal class V4SendNotices(private val show: (String, String?, (() -> Unit)?) -> Unit) {
    private var send = show

    operator fun invoke(message: String, label: String? = null, action: (() -> Unit)? = null) = send(message, label, action)

    fun together(listen: () -> Unit) {
        val lines = mutableListOf<String>()
        var label: String? = null
        var action: (() -> Unit)? = null
        send = { message, button, run ->
            lines.add(message)
            if (run != null) { label = button; action = run }
        }
        try { listen() } finally { send = show }
        if (lines.isNotEmpty()) show(lines.joinToString("\n"), label, action)
    }
}

internal class V4SendResults(
    private val activity: Activity,
    notify: (String, String?, (() -> Unit)?) -> Unit,
    val submitted: MutableSet<String> = linkedSetOf(),
    private val leave: (V4PhotoBatches.Finished) -> Boolean = { false },
    private val showsWaiting: () -> Boolean = { false },
    private val keep: (V4PhotoBatches.Finished, V4PhotoSend.Summary<Uri>) -> Boolean,
    private val changed: () -> Unit,
) {
    private val say = V4SendNotices(notify)
    private val listener: (V4PhotoBatches.Finished) -> Boolean = ::show
    private val teller: (String) -> Unit = { say(it) }

    fun resume() = say.together {
        V4PhotoBatches.listen(listener)
        if (!activity.isFinishing && !activity.isDestroyed) V4Deliveries.listen(teller, changed)
    }

    fun pause() {
        V4PhotoBatches.stopListening(listener)
        V4Deliveries.stopListening(teller)
    }

    private fun show(done: V4PhotoBatches.Finished): Boolean {
        if (activity.isFinishing || activity.isDestroyed || leave(done)) return false
        val summary = done.summary
        val kept = summary.restoreFor(done.order, submitted) { keep(done, summary) }
        val message = V4PhotoSend.message(summary, kept, done.photos) { ShareFileProblems.message(ShareFileProblems.classify(it, null)) }
        val delivery = V4Deliveries.waiting.firstOrNull { it.order == done.order }
        when {
            summary.firstError is V4PhotoBatches.NoMac -> say(UiText.text(V4HomeFace.CHOOSE), UiText.text("Mac 고르기")) { ProductAccess.openFeatureSettings(activity, "connection") }
            summary.failed.isEmpty() && (delivery == null || showsWaiting()) -> Unit
            delivery == null -> say(message, null, null)
            else -> say(message, UiText.text("되돌리기")) { V4Deliveries.cancel(listOf(delivery)) }
        }
        changed()
        return true
    }
}

internal class V4PhotoDelivery(val order: String, val ids: List<String>, val photos: Boolean, val destination: String?, val taken: Int) {
    companion object {
        fun message(count: Int, photos: Boolean = true): String =
            UiText.format(if (photos) "Mac이 사진 {0}장을 받았어요" else "Mac이 파일 {0}개를 받았어요", count)

        fun problem(error: Throwable?): ShareFileProblem? =
            if (error == null || error is TransferFailure && error.reason in setOf("source_changed", "not_found")) null
            else ShareFileProblems.classify(error, null)

        fun message(count: Int, lost: Int, photos: Boolean, problem: ShareFileProblem?): String {
            val line = if (count == 0) UiText.format(if (photos) "사진 {0}장을 보내지 못했어요." else "파일 {0}개를 보내지 못했어요.", lost)
                else UiText.format(if (photos) "Mac이 사진 {0}장을 받았고 {1}장은 보내지 못했어요." else "Mac이 파일 {0}개를 받았고 {1}개는 보내지 못했어요.", count, lost)
            val reason = problem?.let(ShareFileProblems::message) ?: UiText.text("보내기 전에 폰에서 지웠거나 바뀐 항목이에요.")
            return "$line $reason"
        }
    }
}

internal object V4Deliveries {
    private val handler by lazy { Handler(Looper.getMainLooper()) }
    private class Counts(var received: Int = 0, var lost: Int = 0)
    private val totals = LinkedHashMap<Pair<Boolean, ShareFileProblem?>, Counts>()
    private val untold = LinkedHashSet<String>()
    private var teller: ((String) -> Unit)? = null
    private var changed: () -> Unit = {}
    private val telling = Runnable(::flush)

    val waiting: List<V4PhotoDelivery> get() = Sending.line?.batches().orEmpty().filter { !it.preparing }
        .map { V4PhotoDelivery(it.order, it.ids, it.photos, it.mac, it.received) }

    fun listen(tell: (String) -> Unit, moved: () -> Unit) {
        teller = tell
        changed = moved
        flush()
        moved()
    }

    fun stopListening(tell: (String) -> Unit) {
        if (teller !== tell) return
        teller = null
        changed = {}
    }

    fun cancel(batches: List<V4PhotoDelivery>) = V4PhotoBatches.stop(batches.map { it.order }, ::cancelled)

    fun cancelled(result: SendLine.Stopped) {
        untold += V4PhotoCancel.message(mapOf(V4PhotoCancel.Outcome.CANCELLED to result.cancelled,
            V4PhotoCancel.Outcome.ALREADY_TAKEN to result.taken, V4PhotoCancel.Outcome.FAILED to result.failed), result.photos)
        flush()
        changed()
    }

    fun done(photos: Boolean, count: Int, lost: Int, error: Throwable?) {
        if (count > 0 || lost > 0) {
            val problem = if (lost > 0) V4PhotoDelivery.problem(error) else null
            val counts = totals.getOrPut(photos to problem) { Counts() }
            counts.received += count
            counts.lost += lost
        }
        handler.removeCallbacks(telling)
        handler.post(telling)
    }

    private fun flush() {
        val tell = teller ?: return
        val lines = totals.map { (key, counts) ->
            val (photos, problem) = key
            if (counts.lost == 0) V4PhotoDelivery.message(counts.received, photos)
            else V4PhotoDelivery.message(counts.received, counts.lost, photos, problem)
        } + untold
        totals.clear()
        untold.clear()
        if (lines.isNotEmpty()) tell(lines.joinToString("\n"))
        changed()
    }
}
