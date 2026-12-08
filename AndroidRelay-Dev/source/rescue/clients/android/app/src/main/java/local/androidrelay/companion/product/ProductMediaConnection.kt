package local.androidrelay.companion.product

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.IBinder
import android.os.Looper
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

internal object ProductMediaConnection {
    fun <T> withPlayer(c: Context, packageName: String, command: () -> T): T {
        check(Looper.myLooper() != Looper.getMainLooper()) { "busy" }
        val services = listOf("androidx.media3.session.MediaSessionService", "androidx.media3.session.MediaLibraryService")
            .flatMap { action ->
                c.packageManager.queryIntentServices(Intent(action).setPackage(packageName), 0)
                    .mapNotNull { result -> result.serviceInfo?.takeIf { it.exported && it.packageName == packageName }
                        ?.let { Intent(action).setComponent(ComponentName(it.packageName, it.name)) } }
            }.distinctBy { it.component }
        if (services.size != 1) return command()
        val connected = CountDownLatch(1)
        var ready = false
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, service: IBinder) {
                ready = true; connected.countDown()
            }
            override fun onServiceDisconnected(name: ComponentName) { ready = false }
            override fun onNullBinding(name: ComponentName) { connected.countDown() }
            override fun onBindingDied(name: ComponentName) { connected.countDown() }
        }
        return OptionalMediaBinding.run(
            bind = { c.bindService(services.single(), connection, Context.BIND_AUTO_CREATE) },
            awaitReady = { connected.await(250, TimeUnit.MILLISECONDS) && ready },
            unbind = { c.unbindService(connection) },
            bindingDenied = { android.util.Log.i("RelayMedia", "optional_binding_denied") }, command = command)
    }
}
