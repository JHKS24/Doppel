package local.androidrelay.companion.relay

import android.content.Context
import android.os.IBinder
import android.view.Surface
import local.androidrelay.companion.product.ProductSettings

internal object RelayScreenCaptureBridge {
    internal class Entry(val binder: IBinder, val service: IScreenCaptureService) {
        @Volatile var retired = false
        var consumer: Any? = null
        lateinit var death: IBinder.DeathRecipient
    }
    private val entries = LinkedHashMap<String, Entry>()

    fun attach(context: Context, token: String, binder: IBinder): Boolean {
        if (!token.matches(Regex("[0-9a-f]{64}")) || !ProductSettings(context).allows("screen")) return false
        val entry = Entry(binder, IScreenCaptureService.Stub.asInterface(binder))
        entry.death = IBinder.DeathRecipient { remove(token, entry, stop = false) }
        synchronized(entries) {
            entries[token]?.let { return !it.retired && it.binder === binder && binder.isBinderAlive }
            if (entries.values.any { it.binder === binder }) return false
            if (entries.size >= 2 || !binder.isBinderAlive) return false
            try { binder.linkToDeath(entry.death, 0) } catch (_: Exception) { return false }
            entries[token] = entry
        }
        val generation = ScreenSharingRevocation.register(entry) { remove(token, entry, stop = true) }
        if (!binder.isBinderAlive || !ScreenSharingRevocation.current(generation) || !ProductSettings(context).allows("screen")) {
            remove(token, entry, stop = true); return false
        }
        val present = synchronized(entries) { entries[token] === entry }
        if (!present) remove(token, entry, stop = true)
        return present
    }

    fun acquire(token: String): Lease? {
        val entry = synchronized(entries) { entries[token] } ?: return null
        return synchronized(entry) {
            if (entry.retired || entry.consumer != null || !entry.binder.isBinderAlive) null
            else Lease(token, entry).also { entry.consumer = it }
        }
    }
    internal class Lease internal constructor(private val token: String, private val entry: Entry) : java.io.Closeable {
        val isCurrent: Boolean get() = synchronized(entry) {
            !entry.retired && entry.consumer === this && entry.binder.isBinderAlive
        }
        private fun requireOwner() = check(!entry.retired && entry.consumer === this && entry.binder.isBinderAlive) { "capture_lease_closed" }
        fun geometry(): IntArray = synchronized(entry) { requireOwner(); entry.service.geometry() }
        fun start(surface: Surface, width: Int, height: Int) = synchronized(entry) {
            requireOwner(); entry.service.start(surface, width, height)
        }
        fun stop() = synchronized(entry) {
            requireOwner(); entry.service.stop()
        }
        override fun close() = synchronized(entry) {
            if (entry.consumer === this) {
                remove(token, entry, stop = true)
            }
            Unit
        }
    }
    fun detach(token: String) {
        val entry = synchronized(entries) { entries[token] } ?: return
        remove(token, entry, stop = true)
    }
    private fun remove(token: String, entry: Entry, stop: Boolean) {
        synchronized(entry) {
            if (entry.retired) return
            entry.retired = true
            if (stop) runCatching { entry.service.stop() }
            entry.consumer = null
        }
        synchronized(entries) { if (entries[token] === entry) entries.remove(token) }
        ScreenSharingRevocation.remove(entry)
        runCatching { entry.binder.unlinkToDeath(entry.death, 0) }
    }
}
