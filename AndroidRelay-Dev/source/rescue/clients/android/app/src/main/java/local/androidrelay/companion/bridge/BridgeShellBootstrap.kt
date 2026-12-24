package local.androidrelay.companion.bridge

import android.os.Binder
import android.os.IBinder
import local.androidrelay.companion.adb.IRetainedShellBootstrap
import local.androidrelay.companion.adb.RetainedShellHelperBootstrap
import local.androidrelay.companion.adb.readRetainedShellApplicationInfo

internal class BridgeShellBootstrap : IRetainedShellBootstrap.Stub() {
    private fun installed(): RetainedShellHelperBootstrap.Installed {
        val binder = Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java)
            .invoke(null, "package") as IBinder
        val manager = Class.forName("android.content.pm.IPackageManager\$Stub")
            .getMethod("asInterface", IBinder::class.java).invoke(null, binder)
        val info = readRetainedShellApplicationInfo(manager, android.os.Process.myUid() / 100000) as android.content.pm.ApplicationInfo
        val path = java.io.File(info.sourceDir)
        check(path.isFile && path.canonicalPath == info.sourceDir) { "apk_owner_only" }
        return RetainedShellHelperBootstrap.Installed(info.packageName, info.uid, info.sourceDir)
    }
    private val registered = installed().uid
    private val bootstrap = RetainedShellHelperBootstrap(::installed, { android.system.Os.getenv("CLASSPATH") })
    private fun <T> owned(ownerUid: Int, action: (Int) -> T): T {
        val caller = Binder.getCallingUid()
        check(caller >= 10000 && caller == registered && caller == ownerUid) { "owner_only" }
        val identity = Binder.clearCallingIdentity()
        return try { action(caller) } finally { Binder.restoreCallingIdentity(identity) }
    }
    override fun available(apk: String, ownerUid: Int): Boolean = owned(ownerUid) {
        bootstrap.available(it, registered, ownerUid, apk)
    }
    override fun start(apk: String, nonce: String, ownerUid: Int): Boolean = owned(ownerUid) {
        bootstrap.start(it, registered, ownerUid, apk, nonce)
    }
}
