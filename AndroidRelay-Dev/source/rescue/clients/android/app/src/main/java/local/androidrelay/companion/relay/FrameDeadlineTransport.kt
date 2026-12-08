package local.androidrelay.companion.relay

import java.nio.ByteBuffer

internal object FrameDeadlineTransport {
    const val DEADLINE_NS = 150_000_000L
    const val RELAY_WSS_DEADLINE_NS = 100_000_000L
}

internal interface IndependentAccessUnit {
    val generation: Int; val id: Long; val createdNs: Long; val keyframe: Boolean
    val config: ByteArray; val bytes: Int; val packetCount: Int
    fun packet(index: Int): ByteArray
}

internal data class IndependentAUDeadline(val resource: String, val generation: Int, val frameID: Long,
    val createdNs: Long, val completionStartedNs: Long? = null,
    val deadlineNs: Long = FrameDeadlineTransport.DEADLINE_NS,
    val writerStartedNs: Long = createdNs, val completionBudgetNs: Long = COMPLETION_NS) {
    init {
        require(deadlineNs > 0 && createdNs > 0 && createdNs <= Long.MAX_VALUE - deadlineNs) { "invalid" }
        require(completionBudgetNs in COMPLETION_NS..MAX_COMPLETION_NS) { "invalid" }
        require(writerStartedNs >= createdNs && writerStartedNs <= Long.MAX_VALUE - completionBudgetNs) { "invalid" }
        require(completionStartedNs == null || completionStartedNs >= createdNs && completionStartedNs <= Long.MAX_VALUE - completionBudgetNs) { "invalid" }
        require(resource.length == 32 && resource.all { it in '0'..'9' || it in 'a'..'f' }) { "invalid" }
    }
    private val resourceBytes = ByteArray(16) { index ->
        ((resource[index * 2].digitToInt(16) shl 4) or resource[index * 2 + 1].digitToInt(16)).toByte()
    }
    fun expired(now: Long, admissionDeadlineNs: Long = deadlineNs): Boolean {
        check(now >= createdNs) { "invalid_clock" }
        val start = completionStartedNs ?: createdNs
        check(now >= start) { "invalid_clock" }
        return now - start > if (completionStartedNs == null) minOf(deadlineNs, admissionDeadlineNs) else completionBudgetNs
    }
    fun reliableCompletion(): IndependentAUDeadline = copy(completionStartedNs = writerStartedNs)
    fun matches(packet: ByteArray): Boolean {
        if (packet.size <= 80 || packet[0] != 82.toByte() || packet[1] != 86.toByte() ||
            packet[2] != 70.toByte() || packet[3] != 80.toByte()) return false
        for (index in resourceBytes.indices) if (packet[8 + index] != resourceBytes[index]) return false
        val header = ByteBuffer.wrap(packet)
        return header.getInt(28) == generation && header.getLong(36) == frameID
    }
    companion object {
        const val COMPLETION_NS = 1_000_000_000L
        const val MAX_COMPLETION_NS = 8_000_000_000L
        fun completionBudget(bytes: Int): Long =
            (bytes.toLong() * COMPLETION_NS / (128 * 1024)).coerceIn(COMPLETION_NS, MAX_COMPLETION_NS)
        private const val HEX = "0123456789abcdef"
        fun from(frame: IndependentAccessUnit, deadlineNs: Long = FrameDeadlineTransport.DEADLINE_NS,
                 writerStartedNs: Long = frame.createdNs): IndependentAUDeadline {
            val resource = CharArray(32) { index ->
                val byte = frame.config[8 + index / 2].toInt() and 255
                HEX[if (index % 2 == 0) byte ushr 4 else byte and 15]
            }.concatToString()
            return IndependentAUDeadline(resource, frame.generation, frame.id, frame.createdNs, deadlineNs = deadlineNs,
                writerStartedNs = writerStartedNs, completionBudgetNs = completionBudget(frame.bytes))
        }
    }
}
internal enum class IndependentExpiryResult { ACCEPTED, EXPIRED }
internal class IndependentVideoTimeout : IllegalStateException("video_timeout")
internal class IndependentVideoTransportFailure : IllegalStateException("transport_refused")

internal class IndependentExpiringSend(private val live: () -> Boolean,
    private val clock: () -> Long = System::nanoTime,
    private val pause: () -> Unit = { try { Thread.sleep(2) } catch (e: InterruptedException) { Thread.currentThread().interrupt(); throw e } },
    private val failedTransport: () -> Unit = {},
    private val deadlineNs: Long = FrameDeadlineTransport.DEADLINE_NS,
    private val log: (String) -> Unit = {}) {
    private var start = 0L; private var accepted = 0L; private var softExpiry = 0L
    private var sealedExpiry = 0L; private var retries = 0L; private var failed = 0L; private var completionTimeout = 0L
    fun send(deadline: IndependentAUDeadline, ownerLive: () -> Boolean = { true }, seal: () -> ByteArray, native: (ByteArray) -> Int): IndependentExpiryResult {
        var transportFailed = false
        var transportOperation = false
        fun fail(): Nothing {
            transportFailed = true
            failedTransport()
            throw IndependentVideoTransportFailure()
        }
        fun expired(beforeSeal: Boolean): IndependentExpiryResult? {
            if (!deadline.expired(clock(), deadlineNs)) return null
            check(live() && ownerLive() && !Thread.currentThread().isInterrupted) { "cancelled" }
            if (deadline.completionStartedNs != null) {
                completionTimeout++
                log("freshness.committed_timeout decision=retire_owner generation=${deadline.generation} frame=${deadline.frameID}")
                throw IndependentVideoTimeout()
            }
            if (beforeSeal) softExpiry++ else sealedExpiry++
            return IndependentExpiryResult.EXPIRED
        }
        try {
            check(live() && ownerLive() && !Thread.currentThread().isInterrupted) { "cancelled" }
            expired(true)?.let { return it }
            val ciphertext = seal()
            while (true) {
                check(live() && ownerLive() && !Thread.currentThread().isInterrupted) { "cancelled" }
                expired(false)?.let { return it }
                transportOperation = true
                val result = native(ciphertext)
                transportOperation = false
                if (result == 0) { accepted++; return IndependentExpiryResult.ACCEPTED }
                check(live() && ownerLive() && !Thread.currentThread().isInterrupted) { "cancelled" }
                if (result != -3) fail()
                retries++
                expired(false)?.let { return it }
                pause()
            }
        } catch (error: Exception) {
            failed++
            if (error is InterruptedException) Thread.currentThread().interrupt()
            else if (!transportFailed && transportOperation && !Thread.currentThread().isInterrupted &&
                live() && ownerLive()) failedTransport()
            throw error
        }
    }
    fun sample(now: Long): String? {
        if (start == 0L) start = now
        if (now - start < 5_000_000_000L) return null
        val line = "freshness.nativeAdmission.window acceptedFragments=$accepted expiredBeforeSeal=$softExpiry" +
            " expiredSealedUnaccepted=$sealedExpiry queueFullRetries=$retries fatal=$failed committedIDRTimeout=$completionTimeout deadlineMs=${deadlineNs / 1_000_000} committedIDRMaxMs=8000 acceptedCiphertextDrop=0"
        start = now; accepted = 0; softExpiry = 0; sealedExpiry = 0; retries = 0; failed = 0; completionTimeout = 0
        return line
    }
}

internal inline fun observeIndependentAdmission(observe: () -> Unit) { runCatching(observe) }
