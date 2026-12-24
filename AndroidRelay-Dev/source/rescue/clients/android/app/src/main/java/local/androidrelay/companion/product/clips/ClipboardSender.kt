package local.androidrelay.companion.product.clips

import android.app.Activity
import android.content.ClipboardManager
import android.os.Handler
import android.os.Looper
import local.androidrelay.companion.UiText
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.clipboard.ClipboardOneTimeOffer
import local.androidrelay.companion.clipboard.ClipboardOneTimeRejected
import local.androidrelay.companion.clipboard.ClipboardOneTimeRejection
import local.androidrelay.companion.clipboard.ClipboardOneTimeState
import local.androidrelay.companion.clipboard.ClipboardPrivacy
import local.androidrelay.companion.clipboard.PrimaryClipboardCapture
import local.androidrelay.companion.product.ClipboardOneTimePresentation
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.relay.RelayPhoneSessions
import local.androidrelay.companion.sharing.ShareClipboardPresentation
import java.util.concurrent.Executors

internal class ClipboardSender(private val activity: Activity, private val ui: ProductComponents, private val sent: () -> Unit = {}, private val say: (String) -> Unit) {
    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var generation = 0L
    private var shown: ClipboardOneTimeState? = null
    private val clipboard get() = activity.getSystemService(ClipboardManager::class.java)
    private val gone get() = activity.isFinishing || activity.isDestroyed

    fun close() = worker.shutdown()

    fun send(explicit: Boolean) {
        if (!explicit && ClipboardBridgeStore.currentIsLastFromMac(activity)) return
        val clip = clipboard.primaryClip
        if (ClipboardPrivacy.isSensitive(clip?.description)) {
            if (explicit) confirmOneTime(clip?.description?.timestamp ?: 0L)
            return
        }
        val pending = runCatching { PrimaryClipboardCapture.prepare(clip, automatic = !explicit) }.getOrElse {
            if (explicit) say(UiText.text("이미지나 텍스트를 복사한 뒤 다시 보내 주세요."))
            return
        }
        val turn = ++generation
        val application = activity.applicationContext
        worker.execute {
            val result = runCatching { PrimaryClipboardCapture.publish(application, pending) }
            handler.post {
                if (gone || turn != generation) return@post
                when {
                    !explicit && result.getOrNull() == false && activity.hasWindowFocus() -> send(false)
                    explicit -> {
                        if (result.getOrNull() == true) sent()
                        say(when (result.getOrNull()) {
                            true -> ShareClipboardPresentation.toast(RelayPhoneSessions.current()?.paths?.current != null)
                            false -> UiText.text("새 내용이 복사돼 이전 전송을 취소했어요")
                            null -> ShareClipboardPresentation.sendFailure(result.exceptionOrNull(), "복사한 내용을 준비하지 못했어요. 공유 설정과 사진 접근을 확인해 주세요.")
                        })
                    }
                }
            }
        }
    }

    private fun confirmOneTime(timestamp: Long) {
        ui.confirm(UiText.text("민감한 내용"),
            UiText.text("민감한 내용은 자동 공유하거나 기록에 저장하지 않아요. 이번 한 번만 Mac으로 보낼까요?"),
            UiText.text("이번 한 번 보내기")) { sendOnce(timestamp) }
    }

    private fun sendOnce(confirmed: Long) {
        val clip = clipboard.primaryClip
        val pending = try {
            if (clip?.description?.timestamp != confirmed) throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.CLIPBOARD_CHANGED)
            PrimaryClipboardCapture.prepareOneTime(clip)
        } catch (error: ClipboardOneTimeRejected) {
            say(ClipboardOneTimePresentation.rejection(error.reason))
            return
        }
        val turn = ++generation
        val application = activity.applicationContext
        worker.execute {
            val result = runCatching { PrimaryClipboardCapture.publishOneTime(application, pending) }
            handler.post {
                if (gone || turn != generation) return@post
                val words = result.fold(ClipboardOneTimePresentation::state) { error ->
                    (error as? ClipboardOneTimeRejected)?.let { ClipboardOneTimePresentation.rejection(it.reason) }
                        ?: UiText.text("복사한 내용을 읽지 못했어요.")
                }
                words?.let(say)
                observe(announce = false)
            }
        }
    }

    fun observe(announce: Boolean = true) {
        if (gone) return
        val current = ClipboardOneTimeOffer.state
        if (current == shown) return
        val finished = ClipboardOneTimePresentation.finished(shown, current)
        shown = current
        if (announce) finished?.let(say)
    }
}
