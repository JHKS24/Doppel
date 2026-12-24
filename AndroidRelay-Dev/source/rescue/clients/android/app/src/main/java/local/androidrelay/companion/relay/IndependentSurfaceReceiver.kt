package local.androidrelay.companion.relay

import android.media.MediaCodec
import android.media.MediaFormat
import android.os.SystemClock
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import java.io.Closeable
import java.nio.ByteBuffer
import java.util.concurrent.RejectedExecutionException

internal class IndependentSurfaceReceiver(private val resource: String, private val surface: Surface,
    private val recover: () -> Unit, private val failed: () -> Unit,
    private val geometry: (IndependentVideoConfiguration) -> Unit = {},
    private val presented: (IndependentVideoConfiguration) -> Unit = {}, private val presentationInvalidated: () -> Unit = {}) : Closeable {
    init { require(IndependentVideoNative.available) { "unavailable" } }
    private val thread = HandlerThread("relay-reverse-decoder").apply { start() }
    private val handler = Handler(thread.looper)
    private val admission = IndependentEncodedWorkQueue { work ->
        if (!handler.post { work() }) throw RejectedExecutionException("decoder stopped")
    }
    private val decoderInput = IndependentDecoderInputQueue { index, frame ->
        val owner = checkNotNull(codec)
        val buffer = checkNotNull(owner.getInputBuffer(index))
        check(buffer.capacity() >= frame.bytes.size) { "size" }
        buffer.clear(); buffer.put(frame.bytes)
        owner.queueInputBuffer(index, 0, frame.bytes.size, frame.pts, 0)
        if (frame.keyframe) decoder.keyframeAdmitted()
    }
    private var tickAt: Long? = null
    private val tick = Runnable {
        tickAt = null
        if (!stopped && native != 0L) runCatching {
            IndependentVideoNative.receiverTick(native, SystemClock.elapsedRealtime(), false)
            scheduleTick()
        }.onFailure { terminate() }
    }
    private val closeCompletion = IndependentCloseCompletion()
    private var native = 0L
    private val decoder = IndependentDecoderLifecycle<IndependentVideoConfiguration, MediaCodec>(
        create = { createCodec(it, surface) }, release = { old -> runCatching { old.stop() }; old.release() })
    private val codec get() = decoder.value
    private var config: IndependentVideoConfiguration? = null; private var configWire = ByteArray(0)
    private var stopped = false; private var wantsIDR = true
    private var outputGeometryVerified = false
    private val presentation = IndependentPresentationLease(presentationInvalidated)
    private fun scheduleTick() {
        val now = SystemClock.elapsedRealtime()
        val delay = if (!stopped && native != 0L) IndependentVideoNative.receiverDelay(native, now) else -1
        val due = if (delay >= 0) now + delay else null
        if (due == tickAt) return
        handler.removeCallbacks(tick); tickAt = due
        if (due != null) handler.postDelayed(tick, delay)
    }
    fun offer(bytes: ByteArray): Boolean {
        return admission.offer(bytes.size, payload = { consume(bytes) }, recover = {
            runCatching { requestRecovery() }.onFailure { terminate() }
        })
    }
    private fun consume(bytes: ByteArray) {
            try {
                if (!stopped && !admission.isClosed) {
                    if (bytes.size >= 4 && String(bytes, 0, 4, Charsets.US_ASCII) == "RVCF") configure(bytes)
                    else {
                        check(native != 0L) { "invalid" }
                        val result = IndependentVideoNative.receiverFeed(native, bytes, SystemClock.elapsedRealtime())
                        check(result in setOf(0, 2, 3, 4, 5)) { "invalid" }
                    }
                    scheduleTick()
                }
            } catch (_: Exception) { terminate() }
    }
    private fun configure(bytes: ByteArray) {
        val value = IndependentVideoConfiguration.decode(bytes, resource)
        val old = config
        if (old != null && value.generation <= old.generation) {
            check(value.generation < old.generation || bytes.contentEquals(configWire)) { "invalid" }; return
        }
        check(surface.isValid) { "unavailable" }
        releaseCodec(); config = null
        decoder.replace(value)
        var receiver = 0L
        try {
            receiver = IndependentVideoNative.receiverCreate(bytes, object : IndependentVideoNative.ReceiverCallbacks {
                override fun onFrame(id: Long, pts: Long, keyframe: Boolean, bytes: ByteArray): Boolean {
                    if (stopped || config?.generation != value.generation || wantsIDR && !keyframe) return false
                    if (codec == null) return false
                    val annexB = IndependentVideoConfiguration.annexB(bytes, keyframe)
                    val accepted = decoderInput.offer(IndependentDecoderInputQueue.Frame(annexB, pts, keyframe))
                    if (accepted) wantsIDR = false
                    return accepted
                }
                override fun onRecovery() {
                    if (!stopped && config?.generation == value.generation) {
                        if (!decoder.acceptRecoverySignal()) return
                        wantsIDR = true; rebuildDecoder(); recover()
                    }
                }
            })
            check(receiver != 0L) { "unavailable" }
        } catch (error: Exception) {
            if (receiver != 0L) IndependentVideoNative.receiverDestroy(receiver)
            decoder.close(); throw error
        }
        native = receiver; config = value; configWire = bytes.copyOf(); wantsIDR = true; outputGeometryVerified = false
    }
    private fun requestRecovery() {
        if (stopped || native == 0L) return
        wantsIDR = true; rebuildDecoder()
        IndependentVideoNative.receiverTick(native, SystemClock.elapsedRealtime(), true)
        scheduleTick()
    }
    private fun releaseCodec() {
        presentation.invalidate(); decoderInput.clear()
        handler.removeCallbacks(tick); tickAt = null
        if (native != 0L) IndependentVideoNative.receiverDestroy(native); native = 0
        decoder.close()
    }
    private fun createCodec(value: IndependentVideoConfiguration, surface: Surface): MediaCodec {
        val ticket = presentation.epoch
        val candidate = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        try {
            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, value.width, value.height)
            format.setByteBuffer("csd-0", ByteBuffer.wrap(byteArrayOf(0, 0, 0, 1) + value.sps))
            format.setByteBuffer("csd-1", ByteBuffer.wrap(byteArrayOf(0, 0, 0, 1) + value.pps))
            candidate.setCallback(object : MediaCodec.Callback() {
                override fun onInputBufferAvailable(owner: MediaCodec, index: Int) {
                    if (!stopped && codec === owner && !admission.isClosed)
                        runCatching { decoderInput.available(index) }.onFailure { terminate() }
                }
                override fun onOutputBufferAvailable(owner: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                    if (stopped || codec !== owner) return
                    try {
                        if (!outputGeometryVerified) { verifyOutputGeometry(owner.outputFormat); outputGeometryVerified = true }
                        owner.releaseOutputBuffer(index, !wantsIDR && surface.isValid && !admission.isClosed)
                    } catch (_: Exception) { terminate() }
                }
                override fun onOutputFormatChanged(owner: MediaCodec, format: MediaFormat) {
                    if (stopped || codec !== owner) return
                    runCatching { verifyOutputGeometry(format); outputGeometryVerified = true }.onFailure { terminate() }
                }
                override fun onError(owner: MediaCodec, error: MediaCodec.CodecException) {
                    if (!stopped && codec === owner) terminate()
                }
            }, handler)
            candidate.configure(format, surface, null, 0); candidate.start()
            candidate.setOnFrameRenderedListener({ owner, _, _ ->
                if (!stopped && !admission.isClosed && codec === owner && config?.generation == value.generation &&
                    outputGeometryVerified && !wantsIDR && presentation.admit(ticket)) {
                    presented(value)
                }
            }, handler)
            return candidate
        } catch (error: Exception) { candidate.release(); throw error }
    }
    private fun rebuildDecoder() {
        if (config == null) return
        decoderInput.discardFrames()
        if (!decoder.needsRecovery) return
        presentation.invalidate(); outputGeometryVerified = false; decoderInput.clear(); decoder.recover()
    }
    private fun verifyOutputGeometry(format: MediaFormat) {
        val expected = checkNotNull(config)
        val width = format.getInteger(MediaFormat.KEY_WIDTH); val height = format.getInteger(MediaFormat.KEY_HEIGHT)
        val cropKeys = listOf("crop-left", "crop-right", "crop-top", "crop-bottom")
        val crop = cropKeys.map { if (format.containsKey(it)) format.getInteger(it) else null }
        check(IndependentOutputGeometry.valid(expected.width, expected.height, width, height, crop)) { "geometry" }
        if (!outputGeometryVerified) geometry(expected)
    }
    private fun terminate() { if (stopped) return; stopOnWorker(); failed() }
    private fun stopOnWorker() {
        stopped = true; admission.retire(); handler.removeCallbacks(tick); tickAt = null; thread.quitSafely()
        try { releaseCodec(); config = null } finally { closeCompletion.complete() }
    }
    fun close(completed: () -> Unit) { closeCompletion.whenClosed(completed); close() }
    override fun close() {
        admission.close { stopOnWorker() }
    }
}
