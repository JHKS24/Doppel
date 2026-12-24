package local.androidrelay.companion.relay

import java.util.concurrent.CancellationException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

internal enum class GatewayCaptureTermination(val code: Long) {
    VIDEO_EOF(954_000_001L), VIDEO_READ_ERROR(954_000_002L), VIDEO_EMIT_REJECTED(954_000_003L),
    AUDIO_EOF(954_000_004L), AUDIO_READ_ERROR(954_000_005L), AUDIO_EMIT_REJECTED(954_000_006L),
    CONTROL_EOF(954_000_007L), CONTROL_READ_ERROR(954_000_008L), CONTROL_EMIT_REJECTED(954_000_009L),
    PREPARE_DEADLINE(954_000_010L), CONTROL_WRITE_DEADLINE(954_000_011L),
    BROKER_OUTPUT_EOF(954_000_012L), BROKER_OUTPUT_ERROR(954_000_013L), EXPLICIT_CLOSE(954_000_014L);

    val event: local.androidrelay.companion.protocolv2.V2DiagnosticEvent
        get() = if (this == EXPLICIT_CLOSE) local.androidrelay.companion.protocolv2.V2DiagnosticEvent.COUNTER
            else local.androidrelay.companion.protocolv2.V2DiagnosticEvent.FAILURE

    companion object {
        fun lane(lane: Int, detail: Int): GatewayCaptureTermination {
            require(lane in 0..2 && detail in 0..2)
            return entries[lane * 3 + detail]
        }
    }
}

internal class GatewayCaptureLifetime(private val record: (GatewayCaptureTermination) -> Unit) {
    private val closed = AtomicBoolean()
    private val first = AtomicReference<GatewayCaptureTermination?>(null)
    fun get(): Boolean = closed.get()
    fun reason(value: GatewayCaptureTermination) {
        if (first.compareAndSet(null, value)) runCatching { record(value) }
    }
    fun close(cleanup: () -> Unit) {
        reason(GatewayCaptureTermination.EXPLICIT_CLOSE)
        if (closed.compareAndSet(false, true)) cleanup()
    }
    fun deadline(value: GatewayCaptureTermination, close: () -> Unit) {
        reason(value); close()
    }
    fun output(read: () -> Unit, finished: () -> Unit) {
        try {
            read()
            if (!get()) reason(GatewayCaptureTermination.BROKER_OUTPUT_EOF)
        } catch (error: Exception) {
            if (!get() && !cancelled(error)) reason(GatewayCaptureTermination.BROKER_OUTPUT_ERROR)
        } finally { finished() }
    }
    fun lane(lane: Int, read: (ByteArray) -> Int, emit: (Int, ByteArray, Boolean) -> Boolean,
             pressure: (Long) -> Unit, close: () -> Unit) {
        var reading = true
        try {
            val bytes = ByteArray(GatewayProtocol.MAX_MEDIA)
            while (!get()) {
                reading = true
                val count = read(bytes)
                if (count < 0) { reason(GatewayCaptureTermination.lane(lane, 0)); break }
                if (count > 0) {
                    reading = false
                    val started = System.nanoTime()
                    val sent = emit(lane, bytes.copyOf(count), false)
                    if (lane == 0) pressure((System.nanoTime() - started) / 1_000_000)
                    if (!sent) { reason(GatewayCaptureTermination.lane(lane, 2)); break }
                }
            }
        } catch (error: Exception) {
            if (!get() && !cancelled(error)) reason(GatewayCaptureTermination.lane(lane, if (reading) 1 else 2))
        } finally {
            try { emit(lane, ByteArray(0), true) } finally { close() }
        }
    }
    private fun cancelled(error: Exception) = error is CancellationException || error is InterruptedException
}
