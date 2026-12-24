package local.androidrelay.companion.guard
import android.app.Activity
import android.content.Intent
import android.os.Bundle

class PhysicalGuardActivity : local.androidrelay.companion.LocalizedActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        startActivity(Intent(this, GuardSettingsActivity::class.java))
        finish()
    }
}
