package local.androidrelay.companion.clipboard

import local.androidrelay.companion.RelayIdentity

import android.content.AttributionSource
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.Process
import local.androidrelay.companion.adb.RetainedShellProcessIO
import local.androidrelay.companion.adb.RetainedShellProtocol

object NativeClipboardMain {
    @JvmStatic fun main(args: Array<String>) {
        if (android.os.Build.VERSION.SDK_INT < 31) error("unsupported_shell")
        val phoneOwned = args.contentEquals(arrayOf("--phone-owned"))
        val local = args.size == 2 && args[0] == "--local" && args[1].matches(Regex("[a-f0-9]{64}"))
        val retained = args.contentEquals(arrayOf("--retained"))
        val retainedNonce = if (retained) ByteArray(64).also { input ->
            java.io.DataInputStream(System.`in`).readFully(input)
            RetainedShellProtocol.nonce(String(input, Charsets.US_ASCII))
        }.toString(Charsets.US_ASCII) else null
        check(Process.myUid() == 2000 && (args.isEmpty() || local || phoneOwned || retained))
        val service = ClipboardUserService()
        val lifetime = NativeClipboardProcessLifetime(local || phoneOwned, System.`in`, System.out,
            RetainedShellProcessIO::detach,
            { java.util.concurrent.CountDownLatch(1).await() })
        try { lifetime.run {
        val manager = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null)
        val authority = RelayIdentity.bridgeAuthority
        val token = Binder()
        val holder = manager.javaClass.getMethod("getContentProviderExternal", String::class.java,
            Int::class.javaPrimitiveType, IBinder::class.java, String::class.java)
            .invoke(manager, authority, 0, token, "android-relay-clipboard") ?: error("provider_missing")
        try {
            val provider = holder.javaClass.getField("provider").get(holder)
            val call = provider.javaClass.methods.first { it.name == "call" && it.parameterTypes.size == 5
                && it.parameterTypes.first().name == "android.content.AttributionSource" }.apply { isAccessible = true }
            val attribution = AttributionSource.Builder(Process.myUid()).setPackageName("com.android.shell").build()
            val nonce = if (phoneOwned) {
                val start = call.invoke(provider, attribution, authority, "prepare_native_clipboard", null, Bundle()) as Bundle
                if (start.getBoolean("alreadyActive")) service.destroy()
                requireNotNull(start.getString("nonce"))
            } else if (local) args[1] else retainedNonce
            val result = call.invoke(provider, attribution, authority, "attach_native_clipboard", nonce,
                Bundle().apply { putBinder("service", service.asBinder()) }) as? Bundle
            check(result?.getBoolean("success") == true) { "attach_rejected" }
        } finally {
            manager.javaClass.getMethod("removeContentProviderExternalAsUser", String::class.java,
                IBinder::class.java, Int::class.javaPrimitiveType).invoke(manager, authority, token, 0)
        }
        } } finally { service.destroy() }
    }
}
