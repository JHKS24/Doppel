package local.androidrelay.companion.guard
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class GuardReleaseReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) { GuardRuntime.release("local_release") }
}
