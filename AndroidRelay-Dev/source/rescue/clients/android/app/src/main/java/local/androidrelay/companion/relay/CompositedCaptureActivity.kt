package local.androidrelay.companion.relay

import local.androidrelay.companion.UiText
import android.app.Activity
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import android.widget.Toast
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.product.ProductSettings

class CompositedCaptureActivity : LocalizedActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val settings = ProductSettings(this)
        val availability = availability(android.os.Build.VERSION.SDK_INT, settings.enabled("screen"),
            settings.connected, CompositedCaptureProvider.ready)
        if (availability in setOf(Availability.ELIGIBLE, Availability.READY) &&
            checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            if (savedInstanceState == null) requestPermissions(arrayOf(android.Manifest.permission.RECORD_AUDIO), 92)
            return
        }
        if (availability != Availability.ELIGIBLE) {
            Toast.makeText(this, UiText.text(message(availability)), Toast.LENGTH_LONG).show()
            finish(); return
        }
        if (savedInstanceState == null) requestProjection()
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != 92) return
        val ready = CompositedCaptureProvider.ready
        audioPermissionMessage(grantResults, ready)?.let { Toast.makeText(this, UiText.text(it), Toast.LENGTH_LONG).show() }
        if (ready) finish() else requestProjection()
    }
    private fun requestProjection() {
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent(), 91)
        } catch (_: Exception) {
            Toast.makeText(this, UiText.text("화면 공유를 시작하지 못했어요. 앱을 다시 열어 승인해 주세요."), Toast.LENGTH_LONG).show()
            finish()
        }
    }
    @Deprecated("Activity consent callback retained for the existing non-AndroidX activity stack")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 91) return
        if (resultCode == Activity.RESULT_OK && data != null) {
            val settings = ProductSettings(this)
            val now = availability(android.os.Build.VERSION.SDK_INT, settings.enabled("screen"), settings.connected, false)
            if (now != Availability.ELIGIBLE) {
                Toast.makeText(this, UiText.text(message(now)), Toast.LENGTH_LONG).show()
                finish(); return
            }
            val app = applicationContext
            val preparation = object : ResultReceiver(Handler(Looper.getMainLooper())) {
                override fun onReceiveResult(code: Int, result: Bundle?) {
                    val text = if (code == CompositedCaptureService.PREPARATION_READY)
                        "이제 Mac에서 폰 화면을 열어 주세요."
                    else preparationFailure(result?.getString(CompositedCaptureService.PREPARATION_ERROR),
                        paused = !ProductSettings(app).connected)
                    Toast.makeText(app, UiText.text(text), Toast.LENGTH_LONG).show()
                }
            }
            try {
                startForegroundService(Intent(this, CompositedCaptureService::class.java)
                    .putExtra(CompositedCaptureService.RESULT, resultCode).putExtra(CompositedCaptureService.DATA, data)
                    .putExtra(CompositedCaptureService.PREPARATION_RESULT, preparation))
            } catch (_: Exception) {
                Toast.makeText(this, UiText.text(START_FAILED), Toast.LENGTH_LONG).show()
            }
        }
        finish()
    }
    companion object {
        private const val START_FAILED = "화면 공유를 시작하지 못했어요. 앱을 다시 열어 승인해 주세요."

        fun audioPermissionMessage(results: IntArray, ready: Boolean): String? = when {
            results.firstOrNull() != android.content.pm.PackageManager.PERMISSION_GRANTED ->
                "화면만 공유할 수 있어요. 소리도 들으려면 마이크 권한을 허용해 주세요."
            ready -> message(Availability.READY)
            else -> null
        }

        fun message(availability: Availability): String = when (availability) {
            Availability.UNSUPPORTED -> "보기 전용 화면 공유는 Android 12 이상에서 지원해요. 일반 앱 권한을 허용해도 이 제한은 바뀌지 않아요."
            Availability.DISABLED -> "Mac에서 쓰는 기능 > 폰 화면을 켜고 화면 공유 승인을 눌러 주세요."
            Availability.PAUSED -> "연결을 잠시 멈췄어요. 다시 연결한 뒤 화면 공유 승인을 눌러 주세요."
            Availability.READY -> "이미 화면 공유를 승인했어요. Mac에서 폰 화면을 열어 주세요."
            Availability.ELIGIBLE -> error("eligible")
        }

        fun preparationFailure(error: String?, paused: Boolean = false): String = when (error) {
            "unsupported_operation" -> message(Availability.UNSUPPORTED)
            "disabled" -> message(if (paused) Availability.PAUSED else Availability.DISABLED)
            "projection_busy" -> message(Availability.READY)
            else -> START_FAILED
        }

        enum class Availability { UNSUPPORTED, DISABLED, PAUSED, READY, ELIGIBLE }
        fun availability(sdk: Int, enabled: Boolean, connected: Boolean, ready: Boolean): Availability = when {
            sdk < 31 -> Availability.UNSUPPORTED
            !enabled -> Availability.DISABLED
            !connected -> Availability.PAUSED
            ready -> Availability.READY
            else -> Availability.ELIGIBLE
        }
    }
}
