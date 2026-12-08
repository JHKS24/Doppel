package local.androidrelay.companion.sharing

import local.androidrelay.companion.UiText

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.TextView
import local.androidrelay.companion.clipboard.ShareClipboardCapture
import local.androidrelay.companion.product.ProductAccess
import local.androidrelay.companion.product.ProductSettings

class ShareFilesActivity : local.androidrelay.companion.LocalizedActivity() {
    companion object {
        internal fun showRejected(activity: Activity, error: Throwable) {
            val problem = (error as? ShareIntentAdmission.Rejected)?.problem
            val message = if (problem == ShareIntentAdmission.Problem.TOO_MANY_ITEMS)
                UiText.format("한 번에 {0}개까지 보낼 수 있어요. 나눠서 다시 공유해 주세요.", ShareIntentAdmission.MAX_ITEMS)
                else UiText.text("이 앱이 넘긴 항목은 보낼 수 없는 형식이에요. 다른 앱에서 골라 다시 공유해 주세요.")
            AlertDialog.Builder(activity).setTitle(UiText.text("파일을 보낼 수 없어요")).setMessage(message)
                .setPositiveButton(UiText.text("확인")) { _, _ -> activity.finish() }
                .setOnCancelListener { activity.finish() }.show()
        }
    }

    private var pending: ShareClipboardCapture.Pending? = null
    private var cancelWork: (() -> Unit)? = null
    override fun onDestroy() { cancelWork?.invoke(); cancelWork = null; super.onDestroy() }
    private fun <T> confirmedWork(action: (ShareCommitGate) -> T, result: (Result<T>) -> Unit) {
        cancelWork?.invoke()
        val handler = android.os.Handler(android.os.Looper.getMainLooper())
        cancelWork = ShareConfirmedWork.start(60_000, { delay, work ->
            val timer = Runnable { work() }; handler.postDelayed(timer, delay)
            val cancel: () -> Unit = { handler.removeCallbacks(timer) }; cancel
        }, action) { answer -> runOnUiThread { if (!isFinishing && !isDestroyed) result(answer) } }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val bounded = ShareIntentAdmission.sanitizeFilesResult(intent).getOrElse { showRejected(this, it); return }
        setIntent(bounded)
        val uris = ShareIntentAdmission.uris(bounded)
        val settings = ProductSettings(this)
        val types = uris.map { ShareFileRoutes.resolveMime(contentResolver.getType(it), bounded.type) }
        if (types.size == 1) bounded.type = types.single()
        val clipboard = settings.enabled("clipboard") && intent.action == Intent.ACTION_SEND &&
            uris.singleOrNull()?.scheme == "content"
        val choices = ShareFileRoutes.choices(types, clipboard = clipboard,
            files = settings.enabled("files"), photos = settings.enabled("photos"))
        if (choices.isEmpty()) { showSharingOff(types); return }
        SharePausedNotice.whenConnected(this) {
            when {
                choices.size > 1 -> chooseRoute(uris, choices)
                choices.single() == ShareFileRoute.ORIGINAL_FILE -> confirmOriginal(uris)
                else -> startClipboard(uris.single(), routeChosen = false)
            }
        }
    }

    private fun chooseRoute(uris: List<Uri>, choices: List<ShareFileRoute>) {
        val labels = choices.map { route ->
            when (route) {
                ShareFileRoute.ORIGINAL_FILE -> UiText.text("원본 파일 보내기")
                ShareFileRoute.MAC_CLIPBOARD -> UiText.text("Mac 클립보드에 복사")
            }
        }.toTypedArray()
        AlertDialog.Builder(this).setTitle(UiText.text("보내는 방법을 골라 주세요"))
            .setItems(labels) { _, which ->
                when (choices[which]) {
                    ShareFileRoute.ORIGINAL_FILE -> stage(uris)
                    ShareFileRoute.MAC_CLIPBOARD -> startClipboard(uris.single(), routeChosen = true)
                }
            }
            .setNegativeButton(UiText.text("취소")) { _, _ -> finish() }
            .setOnCancelListener { finish() }.show()
    }

    private fun confirmOriginal(uris: List<Uri>) {
        AlertDialog.Builder(this).setTitle(UiText.text("Mac으로 보내기"))
            .setMessage(UiText.format("선택한 파일 {0}개를 전송 대기 목록에 추가해요.", uris.size))
            .setPositiveButton(UiText.text("보내기")) { _, _ -> stage(uris) }
            .setNegativeButton(UiText.text("취소")) { _, _ -> finish() }
            .setOnCancelListener { finish() }.show()
    }

    private fun startClipboard(uri: Uri, routeChosen: Boolean) {
        val capture = ShareClipboardCapture(applicationContext)
        val prepared = try { capture.prepareImage(intent, uri) }
        catch (error: ShareClipboardCapture.InvalidInput) { showClipboardResult(ShareClipboardCapture.Result.Rejected(error.reason)); return }
        pending = prepared
        if (routeChosen && !prepared.oneTimeSensitive) { publishImage(capture); return }
        val confirmation = if (prepared.oneTimeSensitive) ShareClipboardPresentation.sensitiveConfirmation()
            else ShareClipboardPresentation.Message(UiText.text("Mac 클립보드로 보내기"),
                UiText.text("사진을 보내면 Mac에서 ⌘V로 붙여넣을 수 있어요."))
        val action = if (prepared.oneTimeSensitive) ShareClipboardPresentation.sendOnceAction() else UiText.text("보내기")
        AlertDialog.Builder(this).setTitle(confirmation.title).setMessage(confirmation.body)
            .setPositiveButton(action) { _, _ -> publishImage(capture) }
            .setNegativeButton(UiText.text("취소")) { _, _ -> pending = null; finish() }
            .setOnCancelListener { pending = null; finish() }.show()
    }

    private fun showSharingOff(types: List<String>) {
        val photos = types.all { PhotosMimePolicy.supports(it) } && !ProductSettings(this).enabled("photos")
        AlertDialog.Builder(this)
            .setTitle(if (photos) UiText.text("사진 공유가 꺼져 있어요") else UiText.text("파일 공유가 꺼져 있어요"))
            .setMessage(if (photos) UiText.text("설정에서 사진을 켠 뒤 다시 보내 주세요.") else UiText.text("설정에서 파일을 켠 뒤 다시 보내 주세요."))
            .setPositiveButton(UiText.text("설정")) { _, _ ->
                ProductAccess.openFeatureSettings(this, if (photos) "photos" else "files"); finish()
            }.setNegativeButton(UiText.text("취소")) { _, _ -> finish() }
            .setOnCancelListener { finish() }.show()
    }

    private fun publishImage(capture: ShareClipboardCapture) {
        val prepared = pending ?: return
        pending = null
        setContentView(TextView(this).apply { text = UiText.text("이미지 준비 중"); setPadding(24, 48, 24, 24) })
        confirmedWork({ check -> check(); capture.publish(prepared, confirmSensitive = prepared.oneTimeSensitive, authorize = check::checkPreparing, commit = { check.commit(it) }) }) { answer ->
            showClipboardResult(answer.getOrElse { ShareClipboardCapture.Result.Rejected(ShareClipboardCapture.Rejection.READ_FAILED) })
        }
    }

    private fun showClipboardResult(result: ShareClipboardCapture.Result) {
        val message = ShareClipboardPresentation.result(result, ShareClipboardCapture.Kind.IMAGE)
        if (isFinishing || isDestroyed) {
            android.widget.Toast.makeText(applicationContext, message.title, android.widget.Toast.LENGTH_LONG).show(); return
        }
        AlertDialog.Builder(this).setTitle(message.title).setMessage(message.body)
            .setPositiveButton(UiText.text("확인")) { _, _ -> finish() }
            .setOnCancelListener { finish() }.show()
    }

    private fun stage(uris: List<Uri>) {
        setContentView(TextView(this).apply { text = UiText.text("파일 준비 중"); setPadding(24, 48, 24, 24) })
        val application = applicationContext
        val declared = intent.type
        confirmedWork({ check ->
            val store = OutgoingFileStore(application)
            val prepared = mutableListOf<OutgoingFileStore.Prepared>()
            var problem: ShareFileProblem? = null
            try {
                for (uri in uris) {
                    check()
                    try {
                        val mime = ShareFileRoutes.resolveMime(application.contentResolver.getType(uri), declared)
                            .takeUnless { '*' in it } ?: "application/octet-stream"
                        check(); require(mime.length in 1..255)
                        val settings = ProductSettings(application)
                        require(ShareFileRoute.ORIGINAL_FILE in ShareFileRoutes.choices(listOf(mime), false, settings.enabled("files"), settings.enabled("photos")))
                        prepared += store.prepare(uri, if (settings.allows("files")) "files" else "photos", check::checkPreparing, mime)
                    } catch (error: Exception) { check(); if (problem == null) problem = ShareFileProblems.classify(error, null) }
                }
                if (prepared.isEmpty()) 0 to problem else check.commit {
                    var staged = 0
                    for (item in prepared) {
                        try { store.publish(item); staged++ }
                        catch (error: Exception) { if (problem == null) problem = ShareFileProblems.classify(error, null) }
                    }
                    staged to problem
                }
            } finally { prepared.forEach(store::discard) }

        }) { answer ->
            val (staged, problem) = answer.getOrElse { 0 to ShareFileProblems.classify(it, null) }
            val reason = problem?.let(ShareFileProblems::message)
            AlertDialog.Builder(this)
                .setTitle(if (reason == null) UiText.text("전송 대기 중") else if (staged > 0) UiText.text("일부 파일을 준비하지 못했어요") else UiText.text("파일을 준비하지 못했어요"))
                .setMessage(if (reason == null) UiText.text("Mac의 파일 목록에서 새로고침한 뒤 받기를 눌러 주세요.") else if (staged > 0) UiText.format("{0}개는 대기 목록에 있어요.", staged) + " " + reason else reason)
                .setPositiveButton(UiText.text("확인")) { _, _ -> finish() }.setOnCancelListener { finish() }.show()
        }
    }
}
