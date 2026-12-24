package local.androidrelay.companion

import android.app.ActivityManager
import android.app.ActivityOptions
import android.content.Intent
import android.os.Bundle
import android.view.Display

class LauncherActivity : local.androidrelay.companion.LocalizedActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val options = ActivityOptions.makeBasic()
            .setLaunchDisplayId(Display.DEFAULT_DISPLAY)
        startActivity(openTask() ?: Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
            Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP), options.toBundle())
        finish()
    }

    private fun openTask(): Intent? = getSystemService(ActivityManager::class.java).appTasks
        .mapNotNull { runCatching { it.taskInfo }.getOrNull() }
        .firstOrNull { returns(it.baseIntent.component?.className, it.topActivity?.packageName, it.topActivity?.className) }
        ?.let { Intent(it.baseIntent).setFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }

    internal companion object {
        fun returns(base: String?, topPackage: String?, top: String?): Boolean = base == MainActivity::class.java.name &&
            top != null && top != base && topPackage != "com.android.settings"
    }
}
