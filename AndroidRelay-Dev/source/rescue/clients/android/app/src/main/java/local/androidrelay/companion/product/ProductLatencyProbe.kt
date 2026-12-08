package local.androidrelay.companion.product

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import local.androidrelay.companion.relay.RelayDeviceIdentity
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal object ProductLatencyProbe {
    const val CAPABILITY = "latencyProbeV1"
    val actions = setOf("latencyProbeStart")
    private data class Session(val nonce: String, val requestID: String, val scene: LatencyProbeScene, val expires: Long, val authorized: () -> Unit,
                               val shown: LatencyProbeShown = LatencyProbeShown())
    private var session: Session? = null
    const val LAUNCH_FLAGS = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
    const val VISIBLE_WAIT_MS = 3_000L
    fun start(context: Context, parameters: Map<String, Any?>, requestID: String, authorized: () -> Unit, currentAuthority: () -> Unit): JSONObject {
        val nonce = LatencyProbePattern.nonce(parameters)
        val scene = LatencyProbePattern.scene(parameters)
        authorized()
        val cancelled = AtomicBoolean(false)
        val done = CountDownLatch(1)
        var failure: Throwable? = null
        var shown: LatencyProbeShown? = null
        val execute = Runnable {
            try {
                synchronized(this) {
                    check(!cancelled.get()) { "expired" }
                    authorized()
                    check(!cancelled.get()) { "expired" }
                    val old = session
                    if (old?.requestID == requestID) {
                        require(old.nonce == nonce && old.scene == scene) { "invalid" }
                        old.authorized()
                        check(SystemClock.elapsedRealtime() < old.expires) { "expired" }
                        old.shown.reset()
                        shown = old.shown
                        context.startActivity(launchIntent(context, nonce, requestID))
                    } else {
                        val next = Session(nonce, requestID, scene, SystemClock.elapsedRealtime() + 300_000, currentAuthority)
                        session = next
                        shown = next.shown
                        context.startActivity(launchIntent(context, nonce, requestID))
                    }
                }
            } catch (error: Throwable) { failure = error }
            finally { done.countDown() }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) execute.run()
        else {
            Handler(Looper.getMainLooper()).post(execute)
            if (!done.await(2, TimeUnit.SECONDS)) {
                cancelled.set(true)
                error("expired")
            }
        }
        failure?.let { throw it }
        val visible = Looper.myLooper() != Looper.getMainLooper() && shown?.await(VISIBLE_WAIT_MS) == true
        return JSONObject().put("deviceID", RelayDeviceIdentity.read(context)).put("nonce", nonce)
            .put("sequence", "0").put("pattern", "latencyGridV1").put("motion", scene != LatencyProbeScene.STILL).put("scene", scene.wire).put("outcome", "dispatched")
            .put("visible", visible)
    }
    private fun launchIntent(context: Context, nonce: String, requestID: String) =
        Intent(context, LatencyProbeActivity::class.java).putExtra("nonce", nonce).putExtra("requestID", requestID).addFlags(LAUNCH_FLAGS)
    @Synchronized fun shown(nonce: String, requestID: String) {
        session?.takeIf { it.nonce == nonce && it.requestID == requestID }?.shown?.mark()
    }
    @Synchronized fun finished(nonce: String, requestID: String) {
        val old = session ?: return
        if (old.nonce == nonce && old.requestID == requestID) session = old.copy(authorized = { error("expired") })
    }
    @Synchronized fun matches(nonce: String, requestID: String): Boolean =
        session?.let { it.nonce == nonce && it.requestID == requestID } == true
    @Synchronized fun scene(nonce: String, requestID: String): LatencyProbeScene? =
        session?.takeIf { it.nonce == nonce && it.requestID == requestID }?.scene
    @Synchronized fun remainingMillis(nonce: String, requestID: String): Long? = runCatching {
        val current = checkNotNull(session)
        check(current.nonce == nonce && current.requestID == requestID)
        current.authorized()
        (current.expires - SystemClock.elapsedRealtime()).also { check(it > 0) }
    }.getOrNull()
    fun admitted(nonce: String, requestID: String): Boolean = remainingMillis(nonce, requestID) != null
}

internal class LatencyProbeShown {
    private var latch = CountDownLatch(1)
    @Synchronized fun mark() = latch.countDown()
    @Synchronized fun reset() { if (latch.count == 0L) latch = CountDownLatch(1) }
    val isShown: Boolean @Synchronized get() = latch.count == 0L
    fun await(milliseconds: Long): Boolean = synchronized(this) { latch }.await(milliseconds, TimeUnit.MILLISECONDS)
}

internal object LatencyProbePattern {
    const val SIDE = 16
    fun nonce(parameters: Map<String, Any?>): String {
        require(parameters.keys == setOf("nonce") || parameters.keys == setOf("nonce", "motion")) { "invalid" }
        motion(parameters)
        return (parameters["nonce"] as? String)?.also {
            require(it.matches(Regex("[0-9a-f]{32}"))) { "invalid" }
        } ?: error("invalid")
    }
    fun scene(parameters: Map<String, Any?>): LatencyProbeScene = when {
        "motion" !in parameters -> LatencyProbeScene.MOVING
        else -> LatencyProbeScene.entries.singleOrNull { it.wire == parameters["motion"] } ?: error("invalid")
    }
    fun motion(parameters: Map<String, Any?>): Boolean = scene(parameters) != LatencyProbeScene.STILL
    fun bytes(nonce: String, sequence: Long): ByteArray {
        this.nonce(mapOf("nonce" to nonce)); require(sequence in 0..0xffffffffL)
        val data = ByteArray(24)
        data[0] = 0x4c; data[1] = 0x50
        for (i in 0..15) data[i + 2] = nonce.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        for (i in 0..3) data[18 + i] = (sequence shr (24 - 8 * i)).toByte()
        val crc = crc(data.copyOf(22))
        data[22] = (crc shr 8).toByte(); data[23] = crc.toByte()
        return data
    }
    fun white(row: Int, column: Int, bytes: ByteArray): Boolean {
        if (row == 0 || row == 15 || column == 0 || column == 15)
            return when { row == 0 -> column % 2 == 0; column == 15 -> row % 3 == 0; row == 15 -> column % 3 == 1; else -> row % 2 == 1 }
        val bit = (row - 1) * 14 + column - 1
        return bit < 192 && (bytes[bit / 8].toInt() and (1 shl (7 - bit % 8))) != 0
    }
    private fun crc(bytes: ByteArray): Int {
        var result = 0xffff
        for (byte in bytes) {
            result = result xor ((byte.toInt() and 255) shl 8)
            repeat(8) { result = if (result and 0x8000 != 0) (result shl 1) xor 0x1021 else result shl 1; result = result and 0xffff }
        }
        return result
    }
}
