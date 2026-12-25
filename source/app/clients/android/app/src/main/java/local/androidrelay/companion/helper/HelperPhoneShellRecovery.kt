package local.androidrelay.companion.helper

import android.content.Context
import local.androidrelay.companion.adb.HelperPhoneShellRecoveryBootstrap

internal object HelperPhoneShellRecovery {
    fun cleanup(context: Context, identity: HelperExecutionIdentity): Boolean =
        HelperPhoneShellRecoveryBootstrap.cleanup(context.applicationContext, identity).cleanupConfirmed
}
