package local.androidrelay.companion.relay

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class CompanionInstallStatusReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        try { CompanionPackageInstaller.status(context.applicationContext, intent) }
        catch (error: Exception) {
            android.util.Log.e("CompanionUpdate", "Installer status could not be reconciled; no retry was submitted", error)
        }
    }
}
