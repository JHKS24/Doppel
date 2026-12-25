package local.androidrelay.companion.guard

import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Process
import android.provider.Settings
import local.androidrelay.companion.UiText

internal enum class RestrictedSettingsState {
    ALLOWED, RESTRICTED, UNKNOWN;

    companion object {
        private const val OP = "android:access_restricted_settings"

        fun read(context: Context): RestrictedSettingsState {
            if (Build.VERSION.SDK_INT < 33) return ALLOWED
            return try {
                of(context.getSystemService(AppOpsManager::class.java)
                    .unsafeCheckOpNoThrow(OP, Process.myUid(), context.packageName))
            } catch (_: Exception) { UNKNOWN }
        }

        fun of(mode: Int): RestrictedSettingsState = when (mode) {
            AppOpsManager.MODE_ALLOWED -> ALLOWED
            AppOpsManager.MODE_ERRORED, AppOpsManager.MODE_IGNORED -> RESTRICTED
            else -> UNKNOWN
        }
    }
}

internal object RestrictedSettingsGuide {
    const val APP_INFO = "앱 정보 열기"

    fun lines(button: String, target: String) = listOf(
        UiText.format("1. ‘{0}’ 버튼을 눌러 ‘{1}’ 항목을 켜 주세요.", button, target),
        UiText.text("2. ‘제한된 설정’ 창이 뜨면 닫고 ‘앱 정보 열기’를 눌러 주세요. 오른쪽 위 ⋮ 메뉴에서 ‘제한된 설정 허용’을 누르고 본인 확인을 해 주세요."),
        UiText.format("3. ‘{0}’ 버튼을 한 번 더 눌러 켜 주세요.", button),
    )

    fun appInfo(context: Context) = local.androidrelay.companion.product.ProductAccess.apart(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
}
