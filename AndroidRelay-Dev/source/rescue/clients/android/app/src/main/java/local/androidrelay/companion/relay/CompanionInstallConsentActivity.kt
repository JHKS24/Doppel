package local.androidrelay.companion.relay

import android.app.Activity
import android.os.Bundle

class CompanionInstallConsentActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try { CompanionPackageInstaller.launchPreservedConsent(this, intent) }
        catch (error: Exception) {
            android.util.Log.e("CompanionUpdate", "Existing installation confirmation is unavailable; no install was retried", error)
            android.widget.Toast.makeText(this, local.androidrelay.companion.UiText.text("설치 결과를 확인할 수 없어요. 다시 연결해 확인하거나 직접 다시 시도해 주세요."),
                android.widget.Toast.LENGTH_LONG).show()
        } finally { finish() }
    }
}
