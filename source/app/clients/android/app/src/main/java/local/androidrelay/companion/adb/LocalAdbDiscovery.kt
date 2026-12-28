package local.androidrelay.companion.adb

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import java.io.Closeable
import java.net.NetworkInterface
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

internal class LocalAdbDiscovery(context: Context, private val type: String,
                                 private val onPortChanged: ((Int) -> Unit)? = null) : Closeable {
    private val handler = Handler(Looper.getMainLooper())
    private val nsd = context.getSystemService(NsdManager::class.java)
    private val lock = context.applicationContext.getSystemService(WifiManager::class.java)
        .createMulticastLock("relay.local-adb").apply { setReferenceCounted(false) }
    private val ready = CountDownLatch(1)
    @Volatile private var closed = false
    @Volatile private var result = 0
    private var started = false
    private var resolving = false
    private var selectedName: String? = null
    private val queue = ArrayDeque<NsdServiceInfo>()
    private val failures = mutableMapOf<String, Int>()
    private val listener = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(value: String) {}
        override fun onDiscoveryStopped(value: String) {}
        override fun onStartDiscoveryFailed(value: String, error: Int) {
            if (onPortChanged == null) close() else handler.postDelayed({ if (!closed) discover() }, 3_000)
        }
        override fun onStopDiscoveryFailed(value: String, error: Int) {}
        override fun onServiceLost(service: NsdServiceInfo) { handler.post {
            queue.removeAll { it.serviceName == service.serviceName }; failures.remove(service.serviceName)
            if (!closed && selectedName == service.serviceName) {
                selectedName = null; result = 0; onPortChanged?.invoke(0)
            }
        } }
        override fun onServiceFound(service: NsdServiceInfo) { handler.post {
            if (!closed && queue.size < 32) { queue.add(service); resolveNext() }
        } }
    }
    @Suppress("DEPRECATION") private fun resolveNext() {
        if (closed || resolving || queue.isEmpty()) return
        resolving = true
        val next = queue.removeFirst()
        try { nsd.resolveService(next, object : NsdManager.ResolveListener {
            override fun onResolveFailed(service: NsdServiceInfo, error: Int) { handler.post {
                resolving = false; resolveNext()
                val tries = (failures[next.serviceName] ?: 0) + 1; failures[next.serviceName] = tries
                if (tries < 5) handler.postDelayed({
                    if (!closed && failures[next.serviceName] == tries && queue.none { it.serviceName == next.serviceName }) {
                        queue.add(next); resolveNext()
                    }
                }, 1_000L)
            } }
            override fun onServiceResolved(service: NsdServiceInfo) { handler.post {
                resolving = false; failures.remove(next.serviceName)
                val host = service.host
                val own = host != null && (host.isLoopbackAddress || runCatching {
                    NetworkInterface.getNetworkInterfaces().toList().any { network ->
                        network.inetAddresses.toList().any { it == host }
                    }
                }.getOrDefault(false))
                if (!closed && own && service.port in 1..65535) {
                    result = service.port; selectedName = service.serviceName
                    if (onPortChanged == null) close() else { onPortChanged.invoke(result); resolveNext() }
                }
                else resolveNext()
            } }
        }) } catch (_: Exception) { resolving = false; resolveNext() }
    }
    fun start() {
        handler.post { if (!closed && !started) discover() }
    }
    private fun discover() {
        runCatching {
            lock.acquire(); started = true
            nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, listener)
        }.onFailure { close() }
    }
    fun await(timeoutSeconds: Long = 12): Int {
        start()
        try { ready.await(timeoutSeconds, TimeUnit.SECONDS) } finally { close() }
        return result
    }
    override fun close() {
        closed = true; ready.countDown()
        handler.post {
            if (started) { started = false; runCatching { nsd.stopServiceDiscovery(listener) } }
            if (lock.isHeld) runCatching { lock.release() }
            queue.clear()
        }
    }
}
