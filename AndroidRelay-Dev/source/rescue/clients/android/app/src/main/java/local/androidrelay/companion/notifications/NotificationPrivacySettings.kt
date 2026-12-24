package local.androidrelay.companion.notifications

import android.content.Context
import android.content.SharedPreferences
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayPagedSources

class NotificationPrivacySettings(context: Context) {
    private val prefs: SharedPreferences? = synchronized(lock) {
        try {
            context.applicationContext.getSharedPreferences("notification_privacy", Context.MODE_PRIVATE).also {
                val value = it.getBoolean(KEY, false)
                userHidden = it in unavailable || value
                readFailure = it in unavailable
            }
        } catch (_: Exception) { failClosed(); null }
    }
    init { NotificationSensitiveAccess.initialize(context.applicationContext) }
    val hideSensitiveContent: Boolean get() = userHidden
    fun setHideSensitiveContent(value: Boolean) {
        var changed = false
        try {
            synchronized(lock) {
                val storage = prefs ?: error("notification_privacy_storage")
                val old = try { storage.getBoolean(KEY, false) } catch (_: Exception) {
                    unavailable.add(storage); changed = failClosed(); error("notification_privacy_storage")
                }
                if (old == value && storage !in unavailable) { userHidden = old; readFailure = false; return }
                val committed = runCatching { storage.edit().putBoolean(KEY, value).commit() }.getOrDefault(false)
                if (!committed) {
                    val restored = runCatching { storage.edit().putBoolean(KEY, old).commit() }.getOrDefault(false)
                    if (!restored) unavailable.add(storage)
                    val previous = userHidden
                    userHidden = if (restored) old else true
                    readFailure = !restored
                    if (previous != userHidden) { generation++; RelayPagedSources.invalidate("notifications"); changed = true }
                    error("notification_privacy_storage")
                }
                unavailable.remove(storage)
                userHidden = value; readFailure = false
                generation++
                RelayPagedSources.invalidate("notifications")
                changed = true
            }
        } finally { if (changed) ProductSignals.notificationProjectionChanged() }
    }
    companion object {
        private const val KEY = "hideSensitiveContent"
        private val lock = Any()
        private val unavailable = java.util.Collections.newSetFromMap(java.util.WeakHashMap<SharedPreferences, Boolean>())
        @Volatile private var userHidden: Boolean = false
        @Volatile private var associationHidden: Boolean = true
        private val entryForced = ThreadLocal<Boolean>()
        internal val readProof = NotificationReadProof(android.os.SystemClock::elapsedRealtime)
        internal val forcedHidden: Boolean get() = associationHidden || !readProof.permitsCurrent() || entryForced.get() == true
        internal val hidden: Boolean get() = userHidden || forcedHidden
        @Volatile internal var readFailure: Boolean = false
            private set
        @Volatile internal var generation: Long = 0
            private set
        private fun failClosed(): Boolean {
            val changed = !userHidden
            userHidden = true; readFailure = true
            if (changed) { generation++; RelayPagedSources.invalidate("notifications") }
            return changed
        }
        internal fun updateAssociationGate(value: Boolean) {
            val changed = synchronized(lock) {
                if (value) readProof.invalidate()
                if (associationHidden == value) false else {
                    associationHidden = value; generation++; RelayPagedSources.invalidate("notifications"); true
                }
            }
            if (changed) ProductSignals.notificationProjectionChanged()
        }
        internal fun <T> egress(action: (Boolean) -> T): T = synchronized(lock) { action(hidden) }
        internal fun commitEgress(action: () -> Boolean): Boolean = synchronized(lock) { action() }
        internal fun emissionGate(bytes: ByteArray, kind: local.androidrelay.companion.protocolv2.V2RecordKind): ((() -> Boolean) -> Boolean)? {
            return emissionGate(NotificationPrivacyPolicy.requiresGate(bytes, kind))
        }
        internal fun emissionGate(requiresGate: Boolean): ((() -> Boolean) -> Boolean)? {
            if (!requiresGate) return null
            val proof = readProof.capture()
            return { action -> commitEgress {
                val previous = entryForced.get()
                entryForced.set(!readProof.permits(proof))
                try { action() } finally { if (previous == null) entryForced.remove() else entryForced.set(previous) }
            } }
        }
    }
}
