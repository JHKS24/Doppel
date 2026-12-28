package local.androidrelay.companion.helper

import android.content.Context
import android.net.ConnectivityManager
import android.net.DnsResolver
import android.net.InetAddresses
import android.os.CancellationSignal
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Executor
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal data class HelperProbeEndpoint(val host: String, val port: Int)
internal data class HelperProbePeerState(val selectedRoute: String?, val authenticated: Boolean)
internal data class HelperProbeTCPResult(val connected: Boolean, val connectMs: Long?, val route: HelperProbeField)
internal fun interface HelperProbeTCP { suspend fun connect(endpoint: HelperProbeEndpoint): HelperProbeTCPResult }

internal class HelperPhoneReachability(
    private val relayEndpoint: () -> HelperProbeEndpoint?,
    private val peerState: () -> HelperProbePeerState,
    private val tcp: HelperProbeTCP,
) {
    suspend fun collect(arguments: JSONObject): HelperProbeSnapshot {
        if (arguments.keySet() != setOf("endpoint") || arguments.get("endpoint") !is String) throw HelperFailure(HelperError.INVALID)
        val endpoint = arguments.getString("endpoint")
        if (endpoint !in setOf("peer", "relay")) throw HelperFailure(HelperError.INVALID)
        val fields = linkedMapOf<String, HelperProbeField>()
        listOf("sent", "received", "lossPercent", "roundTripMs").forEach { fields[it] = HelperProbeField.unreadable("notCollected") }
        fields["tcpConnected"] = HelperProbeField.unreadable("endpointNotKnown")
        fields["tcpConnectMs"] = HelperProbeField.unreadable("endpointNotKnown")
        fields["selectedRoute"] = HelperProbeField.unreadable("routeUnavailable")
        fields["peerIdentity"] = HelperProbeField.read("notChecked")
        if (endpoint == "peer") {
            val peer = try { peerState() } catch (error: Exception) {
                fields["selectedRoute"] = phoneProbeFailure(error)
                fields["peerIdentity"] = phoneProbeFailure(error)
                return HelperProbeSnapshot(fields)
            }
            peer.selectedRoute?.let { fields["selectedRoute"] = HelperProbeField.cached(it) }
            if (peer.authenticated) fields["peerIdentity"] = HelperProbeField.cached("authenticatedExistingSession")
            return HelperProbeSnapshot(fields)
        }
        val known = try { relayEndpoint() } catch (error: Exception) {
            fields["tcpConnected"] = phoneProbeFailure(error)
            fields["tcpConnectMs"] = phoneProbeFailure(error)
            return HelperProbeSnapshot(fields)
        } ?: return HelperProbeSnapshot(fields)
        try {
            val result = tcp.connect(known)
            fields["tcpConnected"] = HelperProbeField.read(result.connected)
            fields["tcpConnectMs"] = result.connectMs?.let(HelperProbeField::read) ?: HelperProbeField.unreadable("notConnected")
            fields["selectedRoute"] = result.route
        } catch (error: Exception) {
            fields["tcpConnected"] = phoneProbeFailure(error)
            fields["tcpConnectMs"] = phoneProbeFailure(error)
        }
        return HelperProbeSnapshot(fields, mapOf(known.host to "기기"))
    }
}

internal interface HelperPhoneTCPPlatform {
    val route: HelperProbeField
    suspend fun resolve(host: String): List<InetAddress>
    suspend fun connect(address: InetAddress, port: Int, timeoutMs: Int): Boolean
}

internal class HelperPhoneTCPProbe(
    private val platform: () -> HelperPhoneTCPPlatform,
    private val monotonic: () -> Long = { System.nanoTime() / 1_000_000 },
) : HelperProbeTCP {
    override suspend fun connect(endpoint: HelperProbeEndpoint): HelperProbeTCPResult = withTimeoutOrNull(TIMEOUT_MS) {
        val started = monotonic()
        val io = platform()
        val addresses = io.resolve(endpoint.host).ifEmpty { throw PhoneProbeUnreadable("dnsUnavailable") }
        val connected = addresses.any { address ->
            val remaining = TIMEOUT_MS - (monotonic() - started)
            if (remaining <= 0) throw PhoneProbeUnreadable("deadline")
            io.connect(address, endpoint.port, remaining.toInt())
        }
        HelperProbeTCPResult(connected, if (connected) (monotonic() - started).coerceAtLeast(0) else null, io.route)
    } ?: throw PhoneProbeUnreadable("timeout")
    companion object { const val TIMEOUT_MS = 10_000L }
}

internal class AndroidHelperTCPPlatform(context: Context) : HelperPhoneTCPPlatform {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java) ?: throw PhoneProbeUnreadable("serviceUnavailable")
    private val network = connectivity.activeNetwork ?: throw PhoneProbeUnreadable("noActiveNetwork")
    override val route = phoneProbeRead { connectivity.getLinkProperties(network)?.interfaceName?.let { "defaultNetwork:$it" } }
    private val executor = Executor { work -> Dispatchers.IO.dispatch(EmptyCoroutineContext, work) }

    override suspend fun resolve(host: String): List<InetAddress> {
        if (InetAddresses.isNumericAddress(host)) return listOf(InetAddresses.parseNumericAddress(host))
        return suspendCancellableCoroutine { continuation ->
            val cancellation = CancellationSignal()
            continuation.invokeOnCancellation { cancellation.cancel() }
            if (!continuation.isActive) return@suspendCancellableCoroutine
            try {
                DnsResolver.getInstance().query(network, host, DnsResolver.FLAG_NO_RETRY, executor, cancellation,
                    object : DnsResolver.Callback<List<InetAddress>> {
                        override fun onAnswer(answer: List<InetAddress>, rcode: Int) {
                            if (!continuation.isActive) return
                            if (rcode == 0) continuation.resume(answer) else continuation.resumeWithException(PhoneProbeUnreadable("dnsUnavailable"))
                        }
                        override fun onError(error: DnsResolver.DnsException) {
                            if (continuation.isActive) continuation.resumeWithException(PhoneProbeUnreadable("dnsUnavailable"))
                        }
                    })
            } catch (error: Exception) { if (continuation.isActive) continuation.resumeWithException(error) }
        }
    }

    override suspend fun connect(address: InetAddress, port: Int, timeoutMs: Int): Boolean = suspendCancellableCoroutine { continuation ->
        val socket = Socket()
        continuation.invokeOnCancellation { runCatching { socket.close() } }
        executor.execute {
            try {
                if (continuation.isActive) {
                    network.bindSocket(socket)
                    socket.connect(InetSocketAddress(address, port), timeoutMs)
                    if (continuation.isActive) continuation.resume(true)
                }
            } catch (error: Exception) {
                if (continuation.isActive) {
                    if (error is IOException) continuation.resume(false)
                    else continuation.resumeWithException(error)
                }
            } finally { runCatching { socket.close() } }
        }
    }
}
