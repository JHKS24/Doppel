package local.androidrelay.companion.relay

import java.io.DataInputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

internal class ResumableVideo(input: InputStream, preamble: ByteArray, private val clock: () -> Long = System::nanoTime) {
    private val input = DataInputStream(input)
    private val initial = preamble + ByteArray(4).also(this.input::readFully)
    private var metadata = initial
    private var sentMetadata = ByteArray(0)
    private var geometry = initial
    private var configuring = false
    private var prefix = ByteArray(0)
    private var offset = 0
    private var remaining = 0
    private var checkpoint = 0
    var createdNs = 0L; private set
    var readNs = 0L; private set
    var frameBytes = 0; private set
    fun read(bytes: ByteArray): Int {
        while (remaining == 0 && offset >= prefix.size) {
            val first = input.read(); if (first < 0) return -1
            val readAt = clock()
            val header = ByteArray(12); header[0] = first.toByte(); input.readFully(header, 1, 11)
            if (first and 0x80 != 0) { geometry = initial + header; metadata = geometry; configuring = false; continue }
            val packet = ByteBuffer.wrap(header)
            val length = packet.getInt(8)
            require(length in 1..25 * 1024 * 1024) { "size" }
            if (first and 0x40 != 0) {
                if (!configuring) { metadata = geometry; configuring = true }
                require(length <= 65536 && metadata.size + 12 + length <= 262144) { "size" }
                metadata += header + ByteArray(length).also(input::readFully)
                continue
            }
            createdNs = Math.multiplyExact(packet.long and ((1L shl 61) - 1), 1_000L)
            readNs = readAt
            checkpoint = if (first and 0x20 != 0) metadata.size else 0
            configuring = false
            prefix = (if (checkpoint > 0) metadata else ByteArray(0)) + header
            frameBytes = prefix.size + length
            if (checkpoint > 0 && !metadata.contentEquals(sentMetadata)) {
                checkpoint = checkpoint or Int.MIN_VALUE; sentMetadata = metadata
            }
            offset = 0; remaining = length
        }
        val head = ByteBuffer.wrap(bytes).putInt(offset).putInt(checkpoint)
        val copied = minOf(bytes.size - 8, (prefix.size - offset).coerceAtLeast(0))
        if (copied > 0) head.put(prefix, offset, copied)
        val body = minOf(bytes.size - 8 - copied, remaining)
        input.readFully(bytes, 8 + copied, body)
        remaining -= body; offset += copied + body
        return 8 + copied + body
    }
    companion object {
        const val CAPABILITY = "screenVideoResumeV1"
        const val FORMAT = "scrcpy-resume-v1"
    }

    class Recovery(private val request: (() -> Boolean) -> Unit, private val clock: () -> Long) {
        private var outstanding: Long? = null
        private var generation = 0L
        private var completion = IndependentAUDeadline.COMPLETION_NS
        @Synchronized fun checkpoint(bytes: Int) {
            completion = IndependentAUDeadline.MAX_COMPLETION_NS
            outstanding = null; generation++
        }
        @Synchronized fun admitted() { outstanding = null; generation++ }
        fun issued() {
            synchronized(this) { outstanding = clock(); generation++ }
            RelayFailureDiagnostics.video(VideoFlowEvent.SYNC_SENT)
        }
        fun recover() {
            val ticket = synchronized(this) {
                val time = clock()
                if (outstanding?.let { time - it <= completion } == true) null
                else { outstanding = time; generation }
            }
            if (ticket == null) RelayFailureDiagnostics.video(VideoFlowEvent.SYNC_MERGED)
            else request {
                val current = synchronized(this) { generation == ticket }
                if (!current) RelayFailureDiagnostics.video(VideoFlowEvent.SYNC_MERGED)
                current
            }
        }
    }
    class Freshness(requestKeyFrame: (() -> Boolean) -> Unit,
        private val clock: () -> Long = System::nanoTime,
        private val dropped: (VideoFlowEvent) -> Unit = RelayFailureDiagnostics::video,
        private val created: () -> Long = clock,
        private val size: () -> Int = { GatewayProtocol.MAX_MEDIA },
        private val pressure: (Long) -> Unit = {}, private val read: () -> Long = clock) {
        val recovery = Recovery(requestKeyFrame, clock)
        @Volatile private var chain = AtomicLong(0)
        private val progress = AtomicReference(0L to 0L)
        private var sequence = 0L
        private var frame: Admission? = null
        fun fragment(bytes: ByteArray): Admission {
            val header = ByteBuffer.wrap(bytes)
            if (header.int == 0) {
                val checkpoint = header.int and Int.MAX_VALUE > 0
                if (checkpoint) { chain = AtomicLong(Long.MAX_VALUE); recovery.checkpoint(size()) }
                val owner = chain
                frame = Admission(owner, ++sequence, created(), read(), size(), clock, progress,
                    { if (owner === chain) recovery.recover() }, dropped, pressure,
                    { if (checkpoint) recovery.admitted() }, checkpoint)
            }
            return checkNotNull(frame)
        }
    }
    class Admission(private val chain: AtomicLong, private val sequence: Long, private val created: Long, private val read: Long, size: Int,
        private val clock: () -> Long, private val progress: AtomicReference<Pair<Long, Long>>,
        private val requestKeyFrame: () -> Unit, private val dropped: (VideoFlowEvent) -> Unit,
        private val pressure: (Long) -> Unit, private val firstAdmission: () -> Unit,
        checkpoint: Boolean = false) {
        private val discarded = AtomicBoolean()
        private val started = AtomicLong(-1)
        private val completion = if (checkpoint) IndependentAUDeadline.MAX_COMPLETION_NS else IndependentAUDeadline.completionBudget(size)
        fun admitted() {
            val time = clock()
            if (started.compareAndSet(-1, time)) { pressure((time - read).coerceAtLeast(0) / 1_000_000); firstAdmission() }
            progress.getAndUpdate { if (it.first <= sequence) sequence to time else it }
        }
        fun live(budget: Long = FrameDeadlineTransport.DEADLINE_NS): Boolean {
            val start = started.get()
            val time = clock()
            val last = progress.get().let { if (it.first < sequence) maxOf(read, it.second) else read }
            val cause = when {
                sequence >= chain.get() -> VideoFlowEvent.DEPENDENCY
                start < 0 && (time - created > IndependentAUDeadline.COMPLETION_NS || time - last > budget) -> VideoFlowEvent.STALE_START
                start >= 0 && time - start > completion -> VideoFlowEvent.CUT
                else -> return true
            }
            drop(cause); return false
        }
        fun drop(cause: VideoFlowEvent = VideoFlowEvent.REFUSED) {
            if (!discarded.compareAndSet(false, true)) return
            chain.getAndUpdate { minOf(it, sequence) }
            dropped(cause)
            if (started.get() < 0) pressure((clock() - read).coerceAtLeast(0) / 1_000_000)
            requestKeyFrame()
        }
    }
}
