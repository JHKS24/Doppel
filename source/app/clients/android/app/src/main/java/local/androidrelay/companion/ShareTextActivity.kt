package local.androidrelay.companion

import android.content.Intent
import android.os.Bundle
import local.androidrelay.companion.sharing.ShareFilesActivity
import local.androidrelay.companion.sharing.ShareIntentAdmission

class ShareTextActivity : ShareFilesActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        when {
            runCatching { ShareIntentAdmission.isFileInput(intent) }.getOrDefault(false) -> shareFiles()
            intent.action == Intent.ACTION_SEND && intent.hasExtra(Intent.EXTRA_TEXT) -> shareClipboard()
            else -> finish()
        }
    }
}
