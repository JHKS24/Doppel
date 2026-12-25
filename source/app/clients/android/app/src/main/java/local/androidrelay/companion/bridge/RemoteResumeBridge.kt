package local.androidrelay.companion.bridge

import android.content.Context
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import local.androidrelay.companion.product.PhoneMacResume
import local.androidrelay.companion.product.ProductSettings
import java.util.concurrent.atomic.AtomicBoolean
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.relay.*
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

internal object RemoteResumeBridge {
    private val deadlines = Executors.newSingleThreadScheduledExecutor { task -> Thread(task, "resume-deadline").apply { isDaemon = true } }
    private val stateChecks = Executors.newSingleThreadExecutor { task -> Thread(task, "resume-state").apply { isDaemon = true } }
    private val monitors = mutableMapOf<String, Pair<Any, () -> Unit>>()
    fun open(context: Context, config: RelayConfiguration): ParcelFileDescriptor {
        val settings = ProductSettings(context)
        val canResume = settings.allowMacResume
        val channel = RelaySecureChannel(V2Role.PHONE, java.util.Base64.getUrlDecoder().decode(config.encryptionKey),
            config.pairingID, RelayObservations.publisher.sourceEpoch,
            RemoteResumeEndpoint.capabilities(canResume), config.minimumPeerProtocol, V2Transport.LOCAL,
            { RelayConfigurationStore.persistMinimumProtocol(context, config.pairingID, it, config) }, SystemClock::elapsedRealtimeNanos)
        val endpoint = RemoteResumeEndpoint(channel) { PhoneMacResume.request(context, config) }
        val pair = try { ParcelFileDescriptor.createSocketPair() } catch (error: Exception) { endpoint.close(); throw error }
        val input = ParcelFileDescriptor.AutoCloseInputStream(pair[0])
        val output = ParcelFileDescriptor.AutoCloseOutputStream(ParcelFileDescriptor.dup(pair[0].fileDescriptor))
        val outputLock = Any()
        val identity = Any()
        val observing = AtomicBoolean(false)
        fun closePipe() { runCatching { input.close() }; runCatching { output.close() } }
        fun write(frames: List<ByteArray>) = synchronized(outputLock) { frames.forEach { SecureBridgeFrames.write(output, it) } }
        val timeout = deadlines.schedule({ closePipe() }, 8, TimeUnit.SECONDS)
        val observation = RemoteResumeObservation(
            stillValid = valid@{
                if (settings.allowMacResume != canResume) return@valid false
                RelayConfigurationStore.loadPairing(context, config.pairingID)?.encryptionKey == config.encryptionKey
            }, connected = { endpoint.observingHold && settings.connected },
            resumed = {
                try { write(endpoint.phoneResumed(true)) } catch (_: Exception) { }
                finally { closePipe() }
            }, revoked = ::closePipe, execute = { stateChecks.execute(it) })
        Thread({
            try {
                write(endpoint.start())
                while (!endpoint.consumed) {
                    val frame = SecureBridgeFrames.read(input) ?: break
                    write(endpoint.receive(frame))
                    if (endpoint.observingHold && observing.compareAndSet(false, true)) {
                        timeout.cancel(false)
                        val previous = synchronized(monitors) { monitors.put(config.pairingID, identity to ::closePipe) }
                        previous?.second?.invoke()
                        observation.start()
                    }
                }
            } catch (_: Exception) { }
            finally {
                timeout.cancel(false); observation.close()
                synchronized(monitors) { if (monitors[config.pairingID]?.first === identity) monitors.remove(config.pairingID) }
                endpoint.close(); closePipe()
            }
        }, "paired-mac-resume").apply { isDaemon = true; start() }
        return pair[1]
    }
}
