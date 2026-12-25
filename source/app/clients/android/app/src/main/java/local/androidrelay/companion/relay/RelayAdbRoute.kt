package local.androidrelay.companion.relay

import android.content.Context
import local.androidrelay.companion.adb.OnDeviceAdb

internal object RelayAdbRoute {
    fun port(context: Context, configuration: RelayConfiguration): Int = select(
        configuration.screenADBPort,
        if (configuration.screenADBPort == 5555) 0
        else wirelessPort(context),
    )

    fun wirelessPort(context: Context): Int = OnDeviceAdb.wirelessPort(context).takeIf { it != 0 }
        ?: local.androidrelay.companion.clipboard.NativeClipboardBridge.wirelessAdbPort()

    fun select(configured: Int, wireless: Int): Int =
        if (configured != 5555 && wireless in 1..65535) wireless else configured
}
