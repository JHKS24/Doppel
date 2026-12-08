package local.androidrelay.companion.adb

import android.content.Context
import android.os.IBinder
import local.androidrelay.companion.product.ProductSettings
import java.io.Closeable

internal object ApprovedLocalShellBootstrap {
    private val routes = ApprovedLocalBootstrapRegistry<IRetainedShellBootstrap>()
    fun register(binder: IBinder, current: () -> Boolean): Closeable =
        routes.register(IRetainedShellBootstrap.Stub.asInterface(binder)) { binder.isBinderAlive && current() }

    private fun permitted(context: Context) = OnDeviceAdb.brokerApproved(context) &&
        ProductSettings(context).connected

    fun route(context: Context): ApprovedLocalBootstrapRegistry.Lease<IRetainedShellBootstrap>? =
        if (permitted(context)) routes.current() else null

    fun available(context: Context): Boolean {
        if (!permitted(context)) return false
        val lease = routes.current() ?: return false
        return runCatching {
            lease.helper.available(context.applicationInfo.sourceDir, android.os.Process.myUid()) &&
                lease.current() && permitted(context)
        }.getOrDefault(false)
    }

    fun start(context: Context, apk: String, nonce: String, uid: Int,
              route: ApprovedLocalBootstrapRegistry.Lease<IRetainedShellBootstrap>? = routes.current(),
              admitted: () -> Boolean): Boolean {
        check(permitted(context) && admitted()) { "permission" }
        val lease = route ?: return false
        check(apk == context.applicationInfo.sourceDir && uid == android.os.Process.myUid()) { "apk_owner_only" }
        check(lease.current() && admitted()) { "cancelled" }
        check(lease.helper.start(apk, nonce, uid)) { "unavailable" }
        check(lease.current() && permitted(context) && admitted()) { "cancelled" }
        return true
    }
}
