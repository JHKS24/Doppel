package local.androidrelay.companion.guard

import android.content.Context
import android.database.ContentObserver
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.Parcel
import android.os.Process
import java.io.Closeable

internal object GuardSettingsObserver {
    private const val DESCRIPTOR = "local.androidrelay.guard.doubleTapObserver"
    private val uri = Uri.parse("content://settings/system/double_tap_to_sleep")
    private var runtime: GuardSettingsObserverRuntime? = null

    @Synchronized fun call(context: Context, caller: Int, action: String, callback: IBinder, session: String?): Bundle {
        check(caller == 2000) { "unauthorized" }
        require(action == "register" || action == "unregister") { "unsupported" }
        val identity = Binder.clearCallingIdentity()
        try {
            val owner = runtime ?: Owner(context.applicationContext).also { runtime = it }
            val registered = if (action == "register") owner.register(callback, requireNotNull(session))
                else { owner.unregister(callback); false }
            return Bundle().apply {
                putBoolean("registered", registered)
                putInt("ownerUid", Process.myUid())
            }
        } finally { Binder.restoreCallingIdentity(identity) }
    }

    private class Owner(private val context: Context) : GuardSettingsObserverRuntime() {
        override fun observe(callback: IBinder, died: () -> Unit): Closeable {
            val observer = object : ContentObserver(null) {
                override fun onChange(selfChange: Boolean) {
                    val data = Parcel.obtain()
                    try {
                        data.writeInterfaceToken(DESCRIPTOR)
                        if (!callback.transact(IBinder.FIRST_CALL_TRANSACTION, data, null, IBinder.FLAG_ONEWAY)) died()
                    } catch (_: android.os.RemoteException) { died() }
                    finally { data.recycle() }
                }
            }
            context.contentResolver.registerContentObserver(uri, false, observer)
            return Closeable {
                val identity = Binder.clearCallingIdentity()
                try { context.contentResolver.unregisterContentObserver(observer) }
                finally { Binder.restoreCallingIdentity(identity) }
            }
        }
        override fun restore(session: String) {
            local.androidrelay.companion.relay.RelayExecution.inbound.execute {
                val identity = Binder.clearCallingIdentity()
                val restored = try {
                    context.contentResolver.call(Uri.parse("content://" + local.androidrelay.companion.RelayIdentity.bridgeAuthority),
                        "restore_guard_double_tap", session, null)?.getBoolean("restored") == true
                } catch (_: Exception) { false }
                finally { Binder.restoreCallingIdentity(identity) }
                android.util.Log.i("ScreenGuard", "double_tap_death_restore=" + if (restored) "complete" else "pending")
            }
        }
    }
}
