package local.androidrelay.companion.guard

import android.os.Binder
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.os.SystemClock

object GuardPhysicalInputBridge {
    private val lock = Any()
    private val main = Handler(Looper.getMainLooper())
    private val pending = GuardPhysicalInputQueue()
    private var generation = 0L
    private var posted = false
    @Volatile private var owner: IBinder? = null
    @Volatile private var session: String? = null
    private var death: IBinder.DeathRecipient? = null
    val active: Boolean get() = owner?.isBinderAlive == true

    fun bind(id: String, bridge: IBinder): IBinder {
        clear()
        val token = synchronized(lock) { ++generation }
        owner = bridge; session = id
        val recipient = IBinder.DeathRecipient { GuardRuntime.release("heartbeat_lost", id) }
        death = recipient
        bridge.linkToDeath(recipient, 0)
        return object : Binder() {
            override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
                if (getCallingUid() != 2000 || code != IBinder.FIRST_CALL_TRANSACTION) return false
                data.enforceInterface("local.androidrelay.guard.PhysicalInputEvents.v1")
                val sample = GuardPhysicalInputQueue.Sample(data.readInt(), data.readLong(), data.readInt(), data.readInt(), data.readInt())
                if (sample.action !in 0..3 || sample.x !in 0..1_000_000 || sample.y !in 0..1_000_000 || sample.count !in 1..16) {
                    GuardRuntime.release("input_incompatible", id); return false
                }
                var overflow = false
                synchronized(lock) {
                    if (token != generation || session != id || !active) return true
                    if (!pending.offer(sample)) overflow = true
                    else {
                        if (!posted) { posted = true; main.post { drain(id, token) } }
                    }
                }
                if (overflow) GuardRuntime.release("input_incompatible", id)
                return true
            }
        }
    }

    private fun drain(id: String, token: Long) {
        while (true) {
            val value = synchronized(lock) {
                if (generation != token || session != id || !active) return
                pending.poll() ?: run { posted = false; return }
            }
            if (SystemClock.uptimeMillis() - value.time !in 0..1_000) {
                GuardRuntime.release("input_incompatible", id); return
            }
            GuardRuntime.physicalMotion(id, value.action, value.time, value.x / 1_000_000f, value.y / 1_000_000f, value.count)
        }
    }

    fun clear() {
        val previous = owner; val recipient = death
        synchronized(lock) {
            ++generation; owner = null; session = null; death = null; pending.clear(); posted = false
        }
        if (previous == null) return
        if (recipient != null) runCatching { previous.unlinkToDeath(recipient, 0) }
        val data = Parcel.obtain()
        try {
            data.writeInterfaceToken("local.androidrelay.guard.PhysicalInputOwner.v1")
            previous.transact(IBinder.FIRST_CALL_TRANSACTION, data, null, IBinder.FLAG_ONEWAY)
        } catch (_: Exception) {  }
        finally { data.recycle() }
    }
}
