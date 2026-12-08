package local.androidrelay.companion.relay

import android.content.Context
import android.content.SharedPreferences
import android.os.SystemClock

internal object RelayAuthenticatedPeerHistory {
    private data class Entry(val preferences: SharedPreferences, var lastSeen: Long, var persistedAt: Long)
    private val entries = mutableMapOf<String, Entry>()
    @Synchronized fun preferences(context: Context, pairingID: String): SharedPreferences {
        val prefs = context.getSharedPreferences("relay_waiting_state_" + pairingID, Context.MODE_PRIVATE)
        if (!prefs.contains("pairingID")) {
            val legacy = context.getSharedPreferences("relay_waiting_state", Context.MODE_PRIVATE)
            prefs.edit().putString("pairingID", pairingID).apply {
                if (legacy.getString("pairingID", null) == pairingID) {
                    putInt("attempts", legacy.getInt("attempts", 0))
                    putInt("authenticationFailures", legacy.getInt("authenticationFailures", 0))
                    putLong("lastAuthenticatedAtMs", legacy.getLong("lastAuthenticatedAtMs", 0))
                }
            }.apply()
        }
        return prefs
    }
    @Synchronized fun latest(context: Context, pairingID: String): Long? {
        val prefs = preferences(context, pairingID)
        return entries[pairingID]?.takeIf { it.preferences === prefs }?.lastSeen
            ?: prefs.getLong("lastAuthenticatedAtMs", 0).takeIf { it > 0 }
    }
    fun authenticated(context: Context, pairingID: String) {
        val lastSeen = System.currentTimeMillis()
        synchronized(this) {
            val prefs = preferences(context, pairingID)
            val now = SystemClock.elapsedRealtime()
            val previous = entries[pairingID]?.takeIf { it.preferences === prefs }
            val persist = previous == null || now - previous.persistedAt >= 60_000 ||
                prefs.getInt("attempts", 0) != 0 || prefs.getInt("authenticationFailures", 0) != 0
            entries[pairingID] = Entry(prefs, lastSeen, if (persist) now else checkNotNull(previous).persistedAt)
            if (persist) prefs.edit().putLong("lastAuthenticatedAtMs", lastSeen)
                .putInt("attempts", 0).putInt("authenticationFailures", 0).apply()
        }
        local.androidrelay.companion.product.ConnectionOnboarding.authenticated(
            context.getSharedPreferences("product.v1", Context.MODE_PRIVATE))
        if (RelayRuntimeState.isPrimary(pairingID))
            local.androidrelay.companion.product.ProductRuntime.markMacSeen()
        RelayRuntimeState.authenticated(pairingID, lastSeen)
        local.androidrelay.companion.product.AccessibilityUpdateRecovery.macArrived()
    }
    @Synchronized fun forgotten() { entries.clear() }
}
