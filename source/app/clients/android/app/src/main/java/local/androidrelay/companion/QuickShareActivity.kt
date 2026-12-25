package local.androidrelay.companion

import local.androidrelay.companion.UiText

import android.app.Activity
import android.content.ClipboardManager
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import android.widget.Toast
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.clipboard.PrimaryClipboardCapture
import local.androidrelay.companion.sharing.ShareClipboardPresentation
import java.util.concurrent.Executors

class QuickShareActivity : local.androidrelay.companion.LocalizedActivity() {
    private var handled = false

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        handled = state?.getBoolean(STATE_HANDLED) ?: false
    }

    override fun onResume() {
        super.onResume()
        if (intent.action == ACTION_SEND_CLIPBOARD && !hasWindowFocus()) return
        handleAction()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) handleAction()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handled = false
        if (hasWindowFocus()) handleAction()
    }

    private fun handleAction() {
        if (handled) return
        handled = true
        when (intent.action) {
            ACTION_SEND_CLIPBOARD -> sendClipboard()
            ACTION_SEND_SCREENSHOT -> requestScreenshot()
            else -> finish()
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean(STATE_HANDLED, handled)
        super.onSaveInstanceState(outState)
    }

    private fun sendClipboard() {
        val settings = ProductSettings(this)
        if (!settings.enabled("clipboard")) {
            toast(UiText.text("클립보드 공유를 먼저 켜 주세요."))
            finish()
            return
        }
        if (ClipboardBridgeStore.currentIsLastFromMac(this)) {
            toast(UiText.text("이미 Mac에서 받은 내용이에요."))
            finish()
            return
        }
        val clip = runCatching {
            getSystemService(ClipboardManager::class.java).primaryClip
                ?.takeIf { it.itemCount > 0 }
        }.getOrNull()
        if (QuickShareSensitive.needsConfirmation(clip?.description)) {
            startActivity(Intent(this, MainActivity::class.java).setAction(MainActivity.ACTION_CAPTURE_CLIPBOARD)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
            finish()
            return
        }
        val pending = runCatching { PrimaryClipboardCapture.prepare(clip) }.getOrNull()
        if (pending?.content is PrimaryClipboardCapture.Content.Image) {
            val application = applicationContext
            worker.execute {
                val success = runCatching {
                    check(PrimaryClipboardCapture.publish(application, pending)) { "clipboard_changed" }
                }.isSuccess
                runOnUiThread {
                    toast(if (success) UiText.text("이미지를 Mac으로 보낼 준비가 됐어요. 10분 안에 Mac이 받으면 Mac 클립보드에 복사돼요.")
                        else UiText.text("이미지를 준비하지 못했어요."))
                    finish()
                }
            }
            return
        }
        val text = (pending?.content as? PrimaryClipboardCapture.Content.Text)?.value
        if (text.isNullOrEmpty()) {
            toast(UiText.text("보낼 텍스트나 이미지를 먼저 복사해 주세요."))
        } else {
            runCatching { check(PrimaryClipboardCapture.publish(this, checkNotNull(pending))) { "clipboard_changed" } }
                .onSuccess { toast(UiText.text("복사한 내용을 전송 대기 목록에 넣었어요.")) }
                .onFailure { toast(ShareClipboardPresentation.sendFailure(it, "클립보드를 보내지 못했어요.")) }
        }
        finish()
    }

    private fun requestScreenshot() {
        if (!ProductSettings(this).enabled("photos")) {
            toast(UiText.text("사진 공유를 먼저 켜 주세요."))
            finish()
            return
        }
        val manager = getSystemService(MediaProjectionManager::class.java)
        @Suppress("DEPRECATION")
        startActivityForResult(manager.createScreenCaptureIntent(), REQUEST_SCREENSHOT)
    }

    @Deprecated("Dependency-free activity result adapter")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_SCREENSHOT && resultCode == RESULT_OK && data != null) {
            val service = Intent(this, ScreenshotCaptureService::class.java)
                .putExtra(ScreenshotCaptureService.EXTRA_RESULT_CODE, resultCode)
                .putExtra(ScreenshotCaptureService.EXTRA_RESULT_DATA, data)
            startForegroundService(service)
        } else if (requestCode == REQUEST_SCREENSHOT) {
            toast(UiText.text("스크린샷 공유를 취소했어요."))
        }
        finish()
    }

    private fun toast(message: String) = Toast.makeText(this, message, Toast.LENGTH_SHORT).show()

    companion object {
        const val ACTION_SEND_CLIPBOARD = "local.androidrelay.action.SEND_CLIPBOARD_FROM_NOTIFICATION"
        const val ACTION_SEND_SCREENSHOT = "local.androidrelay.action.SEND_SCREENSHOT_FROM_NOTIFICATION"
        private const val REQUEST_SCREENSHOT = 917
        private const val STATE_HANDLED = "handled"
        private val worker = Executors.newSingleThreadExecutor()
    }
}

internal object QuickShareSensitive {
    fun needsConfirmation(description: android.content.ClipDescription?): Boolean =
        local.androidrelay.companion.clipboard.ClipboardPrivacy.isSensitive(description)
}
