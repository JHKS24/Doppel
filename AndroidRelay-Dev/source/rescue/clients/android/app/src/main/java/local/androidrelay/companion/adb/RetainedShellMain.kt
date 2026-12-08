package local.androidrelay.companion.adb

import local.androidrelay.companion.RelayIdentity

import android.content.AttributionSource
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.Process

object RetainedShellMain {
    @JvmStatic fun main(args: Array<String>) {
        check(Process.myUid() == 2000 && args.size == 3) { "shell_only" }
        if (android.os.Build.VERSION.SDK_INT < 31) error("unsupported_version")
        try { android.system.Os.setsid() }
        catch (error: android.system.ErrnoException) {
            check(error.errno == android.system.OsConstants.EPERM &&
                retainedShellOwnSession(java.io.File("/proc/self/stat").readText(), Process.myPid())) { "process_owner_only" }
        }
        if (android.os.Looper.getMainLooper() == null) android.os.Looper.prepareMainLooper()
        RetainedSelfUpdateInstaller.initialize()
        val apk = RetainedShellProtocol.apk(args[0]); val nonce = args[1]
        RetainedShellProtocol.nonce(nonce)
        val broker = RetainedShellService(apk, nonce, args[2].toInt().also { check(it >= 10000 && it.toString() == args[2]) { "owner_only" } })
        val ready = RetainedShellProcessIO.detach()
        try {
            val manager = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null)
            val authority = RelayIdentity.bridgeAuthority
            val token = Binder()
            val holder = manager.javaClass.getMethod("getContentProviderExternal", String::class.java,
                Int::class.javaPrimitiveType, IBinder::class.java, String::class.java)
                .invoke(manager, authority, Process.myUid() / 100000, token, "android-relay-shell") ?: error("provider_missing")
            val result: Bundle
            try {
                val provider = holder.javaClass.getField("provider").get(holder)
                val call = provider.javaClass.methods.first { it.name == "call" && it.parameterTypes.size == 5
                    && it.parameterTypes.first().name == "android.content.AttributionSource" }.apply { isAccessible = true }
                val attribution = AttributionSource.Builder(Process.myUid()).setPackageName("com.android.shell").build()
                result = call.invoke(provider, attribution, authority, "attach_retained_shell", nonce,
                    Bundle().apply { putBinder("service", broker.asBinder()); putString("apk", apk) }) as Bundle
            } finally {
                manager.javaClass.getMethod("removeContentProviderExternalAsUser", String::class.java,
                    IBinder::class.java, Int::class.javaPrimitiveType).invoke(manager, authority, token, Process.myUid() / 100000)
            }
            val owner = IRetainedShellOwner.Stub.asInterface(checkNotNull(result.getBinder("owner")))
            check(RetainedSelfUpdateInstaller.hash(java.io.File(apk)) == result.getString("apkSHA256")) { "apk_owner_only" }
            broker.claim(result.getInt("ownerUid", -1), owner.asBinder())
            check(owner.ready(broker.asBinder())) { "attach_rejected" }
            RetainedShellProcessIO.acknowledge(ready)
            broker.await()
        } catch (error: Throwable) {
            android.util.Log.w("RelayShellBroker", "bootstrap.failed type=${error.javaClass.simpleName}")
            broker.shutdown(RetainedShellEnd.STARTUP_FAILED)
        } finally {
            runCatching { ready.close() }; broker.shutdown(); broker.awaitShutdown(); kotlin.system.exitProcess(0)
        }
    }
}
