package local.androidrelay.companion.guard

import android.os.IBinder
import android.os.Parcel
import android.os.Binder
import android.os.Handler
import android.os.Looper
import java.util.concurrent.atomic.AtomicLong

object GuardPanelBridge {
    private const val DESCRIPTOR = "local.androidrelay.guard.PanelPower.v1"
    @Volatile private var bridge: IBinder? = null
    @Volatile private var session: String? = null
    @Volatile var active = false
        private set
    @Volatile var confirmedDark = false
        private set
    private val main = Handler(Looper.getMainLooper())
    private val generation = AtomicLong()

    fun bind(id: String, value: IBinder) { generation.incrementAndGet(); session = id; bridge = value; active = false; confirmedDark = false }
    fun activate(id: String) { check(id == session && bridge != null) { "stale_session" }; active = true; confirmedDark = true }

    fun guidance(visible: Boolean, completion: (Boolean) -> Unit) {
        if (!active) { completion(true); return }
        val ticket = generation.incrementAndGet()
        var finished = false
        val finish: (Boolean) -> Unit = { ok ->
            if (!finished && generation.get() == ticket && active) {
                finished = true
                confirmedDark = ok && !visible
                completion(ok)
            }
        }
        val callback = object : Binder() {
            override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
                if (code != IBinder.FIRST_CALL_TRANSACTION || getCallingUid() != 2000) return false
                data.enforceInterface("local.androidrelay.guard.PanelPowerReply.v1")
                val ok = data.readInt() == 1
                main.post { finish(ok) }
                return true
            }
        }
        main.postDelayed({ finish(false) }, 1_200)
        if (!send(IBinder.FIRST_CALL_TRANSACTION, visible, callback)) finish(false)
    }

    fun clear() {
        val owner = bridge
        generation.incrementAndGet(); bridge = null; session = null; active = false; confirmedDark = false
        if (owner != null) send(IBinder.FIRST_CALL_TRANSACTION + 1, false, null, owner)
    }

    private fun send(code: Int, visible: Boolean, callback: IBinder?, owner: IBinder? = bridge): Boolean {
        owner ?: return false
        val data = Parcel.obtain()
        return try {
            data.writeInterfaceToken(DESCRIPTOR); data.writeInt(if (visible) 1 else 0)
            data.writeStrongBinder(callback)
            owner.transact(code, data, null, IBinder.FLAG_ONEWAY)
        } catch (_: Exception) { false }
        finally { data.recycle() }
    }
}
