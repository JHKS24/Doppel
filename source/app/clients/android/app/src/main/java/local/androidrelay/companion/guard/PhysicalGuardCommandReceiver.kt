package local.androidrelay.companion.guard
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import local.androidrelay.companion.RelayIdentity
import local.androidrelay.companion.helper.HelperPhoneShellManagementDoor
import local.androidrelay.companion.product.AccessibilityUpdateRecovery

internal const val REPAIR_GUARD_OVERLAY = "local.androidrelay.guard.REPAIR_OVERLAY"

class PhysicalGuardCommandReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (HelperPhoneShellManagementDoor.isActive(context)) {
            val internalRepair = intent.action == REPAIR_GUARD_OVERLAY &&
                HelperPhoneShellManagementDoor.acceptsInternalCommand(context,
                    intent.getStringExtra(HelperPhoneShellManagementDoor.INTERNAL_TOKEN_EXTRA))
            if (!internalRepair) return
        }
        if (intent.action == REPAIR_GUARD_OVERLAY) {
            val pending = goAsync()
            AccessibilityUpdateRecovery.ensure(context,
                setOf(RelayIdentity.component("guard.GuardAccessibilityService")))
                .whenComplete { _, _ -> pending.finish() }
        } else GuardClient.release(context)
    }
}
