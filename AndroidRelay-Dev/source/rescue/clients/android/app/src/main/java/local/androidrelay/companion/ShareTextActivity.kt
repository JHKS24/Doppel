package local.androidrelay.companion

import local.androidrelay.companion.UiText

import android.app.AlertDialog
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import local.androidrelay.companion.sharing.ShareConfirmedWork
import local.androidrelay.companion.clipboard.ShareClipboardCapture
import local.androidrelay.companion.sharing.ShareClipboardPresentation
import local.androidrelay.companion.sharing.SharingPreferences
import local.androidrelay.companion.sharing.SharingSettingsActivity
import local.androidrelay.companion.sharing.ShareFilesActivity

class ShareTextActivity : local.androidrelay.companion.LocalizedActivity() {
    private var pending: ShareClipboardCapture.Pending? = null
    private var cancelWork: (() -> Unit)? = null
    override fun onDestroy() { cancelWork?.invoke(); cancelWork = null; super.onDestroy() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val fileInput = runCatching { local.androidrelay.companion.sharing.ShareIntentAdmission.isFileInput(intent) }.getOrDefault(false)
        if (fileInput) {
            local.androidrelay.companion.sharing.ShareIntentAdmission.sanitizeFilesResult(intent)
                .onSuccess { bounded -> startActivity(bounded.setClass(this, ShareFilesActivity::class.java)); finish() }
                .onFailure { ShareFilesActivity.showRejected(this, it) }
            return
        }
        if (intent.action != Intent.ACTION_SEND || !intent.hasExtra(Intent.EXTRA_TEXT)) { finish(); return }
        if (!SharingPreferences.enabled(this, SharingPreferences.CLIPBOARD)) {
            AlertDialog.Builder(this).setTitle(UiText.text("클립보드 공유가 꺼져 있어요"))
                .setMessage(UiText.text("설정에서 클립보드를 켠 뒤 다시 보내 주세요."))
                .setPositiveButton(UiText.text("설정")) { _, _ ->
                    startActivity(Intent(this, SharingSettingsActivity::class.java)); finish()
                }.setNegativeButton(UiText.text("취소")) { _, _ -> finish() }
                .setOnCancelListener { finish() }.show()
            return
        }
        local.androidrelay.companion.sharing.SharePausedNotice.whenConnected(this) { confirmText() }
    }

    private fun confirmText() {
        val capture = ShareClipboardCapture(applicationContext)
        val prepared = try { capture.prepareText(intent) }
        catch (error: ShareClipboardCapture.InvalidInput) { showResult(ShareClipboardCapture.Result.Rejected(error.reason)); return }
        pending = prepared
        val confirmation = if (prepared.oneTimeSensitive) ShareClipboardPresentation.sensitiveConfirmation()
            else ShareClipboardPresentation.Message(UiText.text("Mac으로 보내기"), UiText.text("선택한 텍스트를 Mac 클립보드로 보내요."))
        val action = if (prepared.oneTimeSensitive) ShareClipboardPresentation.sendOnceAction() else UiText.text("보내기")
        AlertDialog.Builder(this).setTitle(confirmation.title).setMessage(confirmation.body)
            .setNegativeButton(UiText.text("취소")) { _, _ -> cancel() }
            .setPositiveButton(action) { _, _ -> publish(capture) }
            .setOnCancelListener { cancel() }.show()
    }

    private fun cancel() { cancelWork?.invoke(); pending = null; finish() }

    private fun publish(capture: ShareClipboardCapture) {
        val prepared = pending ?: return
        pending = null
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        cancelWork = ShareConfirmedWork.start(60_000, { delay, work ->
            val timer = Runnable { work() }; handler.postDelayed(timer, delay)
            val cancel: () -> Unit = { handler.removeCallbacks(timer) }; cancel
        }, { gate ->
            capture.publish(prepared, confirmSensitive = prepared.oneTimeSensitive,
                authorize = gate::checkPreparing, commit = { gate.commit(it) })
        }) { answer -> runOnUiThread {
            if (!isFinishing && !isDestroyed) showResult(answer.getOrElse {
                ShareClipboardCapture.Result.Rejected(ShareClipboardCapture.Rejection.READ_FAILED)
            })
        } }

    }

    private fun showResult(result: ShareClipboardCapture.Result) {
        val message = ShareClipboardPresentation.result(result, ShareClipboardCapture.Kind.TEXT)
        if (isFinishing || isDestroyed) { Toast.makeText(applicationContext, message.title, Toast.LENGTH_LONG).show(); return }
        AlertDialog.Builder(this).setTitle(message.title).setMessage(message.body)
            .setPositiveButton(UiText.text("확인")) { _, _ -> finish() }
            .setOnCancelListener { finish() }.show()
    }

}
