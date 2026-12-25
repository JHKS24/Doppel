package local.androidrelay.companion.guard

import android.os.IBinder
import java.io.Closeable

internal abstract class GuardSettingsObserverRuntime {
    protected abstract fun observe(callback: IBinder, died: () -> Unit): Closeable
    protected abstract fun restore(session: String)
    private inner class Registration(val callback: IBinder, val session: String) {
        var observer: Closeable? = null
        val death = IBinder.DeathRecipient { remove(this, true) }
    }
    private val registrations = mutableMapOf<IBinder, Registration>()

    @Synchronized fun register(callback: IBinder, session: String): Boolean {
        require(java.util.UUID.fromString(session).toString() == session) { "invalid_session" }
        unregister(callback)
        check(registrations.size < 4) { "busy" }
        val registration = Registration(callback, session)
        registrations[callback] = registration
        try {
            callback.linkToDeath(registration.death, 0)
            val observer = observe(callback) { remove(registration, true) }
            if (registrations[callback] === registration) registration.observer = observer
            else observer.close()
            if (!callback.isBinderAlive) remove(registration, true)
            return registrations[callback] === registration
        } catch (error: Exception) {
            remove(registration, !callback.isBinderAlive)
            throw error
        }
    }

    @Synchronized fun unregister(callback: IBinder) {
        registrations[callback]?.let { remove(it, false) }
    }

    @Synchronized private fun remove(registration: Registration, died: Boolean) {
        if (registrations[registration.callback] !== registration) return
        registrations.remove(registration.callback)
        try { if (died) restore(registration.session) }
        finally {
            try { registration.observer?.close() }
            finally { registration.callback.unlinkToDeath(registration.death, 0) }
        }
    }
}
