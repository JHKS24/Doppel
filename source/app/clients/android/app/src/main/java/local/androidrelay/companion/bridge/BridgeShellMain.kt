package local.androidrelay.companion.bridge

import local.androidrelay.companion.RelayIdentity

import android.content.AttributionSource
import android.os.Binder
import android.os.Bundle
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.Process

object BridgeShellMain {
    const val PAIRING_MISSING = "pairing_missing"
    private const val PAIRING_MISSING_EXIT = 3
    @JvmStatic fun main(args: Array<String>) {
        check(Process.myUid() == 2000 && args.size in 1..3)
        val operation = args.first()
        val pairingID = args.getOrNull(1)
        require(pairingID == null || (operation == "--secure-v2" &&
            runCatching { java.util.UUID.fromString(pairingID).toString() == pairingID }.getOrDefault(false)))
        require(operation in setOf("--secure-v2", "--provision-info-v2", "--provision-v2"))
        val carrier = LocalBridgeCarrier.parse(args.getOrNull(2))
        if (android.os.Build.VERSION.SDK_INT < 31) error("unsupported_version")
        val manager = Class.forName("android.app.ActivityManager").getMethod("getService").invoke(null)
        val authority = RelayIdentity.bridgeAuthority
        val token = Binder()
        val holder = manager.javaClass.getMethod("getContentProviderExternal", String::class.java,
            Int::class.javaPrimitiveType, IBinder::class.java, String::class.java)
            .invoke(manager, authority, 0, token, "android-relay-secure") ?: error("provider_missing")
        var status = 1
        try {
            val provider = holder.javaClass.getField("provider").get(holder)
            (provider as android.os.IInterface).asBinder().linkToDeath({ kotlin.system.exitProcess(0) }, 0)
            val call = provider.javaClass.methods.first { it.name == "call" && it.parameterTypes.size == 5
                && it.parameterTypes.first().name == "android.content.AttributionSource" }.apply { isAccessible = true }
            val attribution = AttributionSource.Builder(Process.myUid()).setPackageName("com.android.shell").build()
            fun invoke(method: String, extras: Bundle = Bundle()) = call.invoke(provider, attribution, authority, method, null, extras) as Bundle
            when (operation) {
                "--provision-info-v2" -> {
                    System.out.write(checkNotNull(invoke("provision_info_v2").getByteArray("reply"))); System.out.flush()
                }
                "--provision-v2" -> {
                    val proposal = checkNotNull(SecureBridgeFrames.read(System.`in`, 16_384))
                    val result = invoke("provision_v2", Bundle().apply { putByteArray("request", proposal) })
                    SecureBridgeFrames.write(System.out, checkNotNull(result.getByteArray("reply")), 16_384)
                }
                else -> {
                    val reply = invoke("secure_bridge_attach", Bundle().apply {
                        putBinder("shellBootstrap", BridgeShellBootstrap())
                        pairingID?.let { putString("pairingID", it) }
                        carrier?.let { putString("localTransport", it.argument) }
                    })
                    reply.classLoader = BridgeShellMain::class.java.classLoader
                    if (reply.getString("error") == PAIRING_MISSING) { status = PAIRING_MISSING_EXIT; return }
                    val pipe = SecureBridgePipe.receive(reply)
                    val fromApp = ParcelFileDescriptor.AutoCloseInputStream(pipe)
                    val toApp = ParcelFileDescriptor.AutoCloseOutputStream(ParcelFileDescriptor.dup(pipe.fileDescriptor))
                    Thread({
                        try { System.`in`.copyTo(toApp, 32_768) }
                        finally { runCatching { toApp.close() }; runCatching { fromApp.close() }; kotlin.system.exitProcess(0) }
                    }, "secure-shell-input").apply { isDaemon = true; start() }
                    try { fromApp.copyTo(System.out, 32_768); System.out.flush() }
                    finally { fromApp.close(); toApp.close() }
                }
            }
            status = 0
        } finally {
            val released = runCatching { manager.javaClass.getMethod("removeContentProviderExternalAsUser", String::class.java,
                IBinder::class.java, Int::class.javaPrimitiveType).invoke(manager, authority, token, 0) }.isSuccess
            kotlin.system.exitProcess(if (status == 0 && !released) 1 else status)
        }
    }
}
