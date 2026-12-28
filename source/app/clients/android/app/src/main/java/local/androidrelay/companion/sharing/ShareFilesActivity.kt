package local.androidrelay.companion.sharing

import local.androidrelay.companion.UiText

import local.androidrelay.companion.product.ProductComponents
import android.content.ClipDescription
import android.content.Intent
import android.net.Uri
import android.widget.Toast
import local.androidrelay.companion.clipboard.ShareClipboardCapture
import local.androidrelay.companion.product.ProductAccess
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.v4.V4HomeFace
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayPhoneSessions

abstract class ShareFilesActivity : local.androidrelay.companion.LocalizedActivity() {
    private val ui by lazy { ProductComponents(this) }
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

    protected fun shareFiles() {
        val bounded = ShareIntentAdmission.sanitizeFilesResult(intent).getOrElse { rejected(); return }
        setIntent(bounded)
        val uris = ShareIntentAdmission.uris(bounded)
        val declared = bounded.type
        val settings = ProductSettings(this)
        val clipboard = bounded.action == Intent.ACTION_SEND && settings.enabled("clipboard")
        if (ShareFileRoutes.filesOnly(clipboard, settings.enabled("files"), settings.enabled("photos"),
                bounded.getBooleanExtra(ClipDescription.EXTRA_IS_SENSITIVE, false))) {
            shareOriginal(uris, listOf(ShareFileRoutes.resolveMime(null, declared)))
            return
        }
        val resolver = applicationContext.contentResolver
        confirmedWork({ gate ->
            uris.map { uri ->
                gate.checkPreparing()
                ShareFileRoutes.resolveMime(resolver.getType(uri), declared)
            }
        }) { answer ->
            val types = answer.getOrElse { problem(UiText.text("파일을 준비하지 못했어요"),
                ShareFileProblems.message(ShareFileProblems.classify(it, null))); return@confirmedWork }
            showRoutes(uris, types)
        }
    }

    private fun showRoutes(uris: List<Uri>, types: List<String>) {
        val settings = ProductSettings(this)
        if (types.size == 1) intent.type = types.single()
        val sensitive = intent.getBooleanExtra(ClipDescription.EXTRA_IS_SENSITIVE, false)
        val clipboard = settings.enabled("clipboard") && intent.action == Intent.ACTION_SEND
        val files = settings.enabled("files")
        val choices = ShareFileRoutes.choices(types, clipboard, files, settings.enabled("photos"), sensitive)
        when {
            choices.size > 1 -> chooseRoute(uris, types, choices)
            choices.firstOrNull() == ShareFileRoute.ORIGINAL_FILE -> {
                val (items, formats) = ShareFileRoutes.originals(uris, types, files)
                if (items.size < uris.size) {
                    val skipped = UiText.format("파일 {0}개를 보내지 못했어요.", uris.size - items.size)
                    Toast.makeText(applicationContext, skipped + " " + UiText.text("파일 공유가 꺼져 있어요"), Toast.LENGTH_LONG).show()
                }
                shareOriginal(items, formats)
            }
            choices.isNotEmpty() -> shareClipboard(uris.single())
            sensitive && !settings.enabled("clipboard") -> clipboardOff()
            sensitive -> rejected()
            else -> showSharingOff(types)
        }
    }

    private fun chooseRoute(uris: List<Uri>, types: List<String>, choices: List<ShareFileRoute>) {
        val labels = choices.map { route ->
            when (route) {
                ShareFileRoute.ORIGINAL_FILE -> UiText.text("원본 파일 보내기")
                ShareFileRoute.MAC_CLIPBOARD -> UiText.text("Mac 클립보드에 복사")
            }
        }
        ui.choices(UiText.text("보내는 방법을 골라 주세요"), labels, onCancel = ::finish) { which ->
            when (choices[which]) {
                ShareFileRoute.ORIGINAL_FILE -> shareOriginal(uris, types)
                ShareFileRoute.MAC_CLIPBOARD -> shareClipboard(uris.single())
            }
        }
    }

    protected fun shareClipboard(uri: Uri? = null) {
        if (!ProductSettings(this).enabled("clipboard")) { clipboardOff(); return }
        SharePausedNotice.whenConnected(this) { publishClipboard(uri) }
    }

    private fun publishClipboard(uri: Uri?) {
        val capture = ShareClipboardCapture(applicationContext)
        val kind = if (uri == null) ShareClipboardCapture.Kind.TEXT else ShareClipboardCapture.Kind.IMAGE
        confirmedWork({ gate ->
            val item = if (uri == null) capture.prepareText(intent) else capture.prepareImage(intent, uri)
            capture.publish(item, authorize = gate::checkPreparing, commit = { gate.commit(it) })
        }) { answer ->
            when (val result = answer.getOrElse {
                ShareClipboardCapture.Result.Rejected((it as? ShareClipboardCapture.InvalidInput)?.reason
                    ?: ShareClipboardCapture.Rejection.READ_FAILED)
            }) {
                is ShareClipboardCapture.Result.Offered -> sent(result.oneTimeSensitive)
                is ShareClipboardCapture.Result.Rejected -> problem(UiText.text("Mac으로 보내지 않았어요"),
                    ShareClipboardPresentation.reason(result.reason, kind))
            }
        }
    }

    private fun clipboardOff() {
        ui.confirm(UiText.text("클립보드 공유가 꺼져 있어요"), UiText.text("클립보드 공유를 켠 뒤 다시 보내 주세요."),
            UiText.text("클립보드 설정 열기"), onCancel = ::finish) {
            ProductAccess.openFeatureSettings(this, "clipboard")
            finish()
        }
    }

    private fun showSharingOff(types: List<String>) {
        val photos = types.all { PhotosMimePolicy.supports(it) } && !ProductSettings(this).enabled("photos")
        ui.confirm(UiText.text(if (photos) "사진 공유가 꺼져 있어요" else "파일 공유가 꺼져 있어요"),
            UiText.text(if (photos) "사진 공유를 켠 뒤 다시 보내 주세요." else "파일 공유를 켠 뒤 다시 보내 주세요."),
            UiText.text(if (photos) "사진 설정 열기" else "파일 설정 열기"), onCancel = ::finish) {
            ProductAccess.openFeatureSettings(this, if (photos) "photos" else "files")
            finish()
        }
    }

    private fun sent(oneTime: Boolean = false) {
        val connected = RelayPhoneSessions.current()?.paths?.current != null
        Toast.makeText(applicationContext, ShareClipboardPresentation.toast(connected, oneTime), Toast.LENGTH_SHORT).show()
        finish()
    }

    private fun rejected() = problem(UiText.text("파일을 보낼 수 없어요"),
        UiText.text("이 앱에서 공유한 항목은 보낼 수 없는 형식이에요. 다른 앱에서 골라 다시 공유해 주세요."))

    private fun problem(title: String, message: String) {
        ui.help(title, message, closed = ::finish)
    }

    private fun shareOriginal(uris: List<Uri>, types: List<String>) =
        SharePausedNotice.whenConnected(this) { stage(uris, types) }

    private fun stage(uris: List<Uri>, types: List<String>) {
        val mac = RelayConfigurationStore.primaryPairingID(this) ?: return chooseMac()
        val settings = ProductSettings(this)
        ShareFilesService.start(this, ShareFileRequest(uris, intent.type, mac, ShareFileRoutes.feature(types, settings.enabled("files"), settings.enabled("photos"))))
        finish()
    }

    private fun chooseMac() {
        ui.confirm(UiText.text(V4HomeFace.CHOOSE), UiText.text("앱에서 연결을 확인한 뒤 다시 보내 주세요."), UiText.text("Mac 고르기"), onCancel = ::finish) {
            ProductAccess.openFeatureSettings(this, "connection")
            finish()
        }
    }
}
