package local.androidrelay.companion.relay

import android.content.Context
import java.util.UUID

object RelayDeviceIdentity {
    private const val PREFERENCES = "private_relay_identity"
    private const val DEVICE_ID = "installation_id"

    @Synchronized fun read(context: Context): String {
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        preferences.getString(DEVICE_ID, null)?.let { return it }
        val generated = UUID.randomUUID().toString().lowercase()
        preferences.edit().putString(DEVICE_ID, generated).apply()
        return generated
    }
}
