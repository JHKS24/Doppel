package local.androidrelay.companion.relay

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class RelayBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (!RelayStartupCoordinator.handles(intent?.action)) return
        RelayStartupCoordinator.restore(context)
        if (local.androidrelay.companion.product.ProductSettings(context).off) {
            local.androidrelay.companion.product.PhoneOff.showNotice(context)
            return
        }
        local.androidrelay.companion.clipboard.BackgroundClipboard.initialize(context)
        local.androidrelay.companion.adb.OnDeviceAdb.recover(context,
            afterBoot = intent?.action == Intent.ACTION_BOOT_COMPLETED || intent?.action == Intent.ACTION_USER_UNLOCKED)
    }
}
