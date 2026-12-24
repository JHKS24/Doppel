package local.androidrelay.companion.relay

import java.util.ArrayDeque

internal const val FIND_STOP_KEY = "stopFindMac"

enum class RelaySendPriority { INPUT_CONTROL, SCREEN_AUDIO, EVENT, REPLY, SNAPSHOT, BULK;
    companion object {
        fun record(kind: local.androidrelay.companion.protocolv2.V2RecordKind): RelaySendPriority =
            if (kind == local.androidrelay.companion.protocolv2.V2RecordKind.SCREEN_SIGNAL) INPUT_CONTROL else when (RelayLane.record(kind)) {
            RelayLane.INPUT_CONTROL -> INPUT_CONTROL
            RelayLane.SCREEN_AUDIO -> SCREEN_AUDIO
            RelayLane.BULK -> BULK
            RelayLane.REQUESTS_EVENTS -> REPLY
        }
    }
}

internal class RelayEgress(private val buffered: () -> Long, private val send: (ByteArray) -> Boolean,
    private val now: () -> Long, private val wake: () -> Unit, private val failed: (String) -> Unit,
    private val limit: Int = 4 * 1024 * 1024,
    private val physicalAdmission: (Int) -> Boolean = { true },
    private val mediaTimeout: () -> Unit = {},
    private val mediaClock: () -> Long = System::nanoTime,
    private val mediaDeadlineNs: Long = FrameDeadlineTransport.DEADLINE_NS,
    private val videoSend: ((Int, () -> ByteArray?) -> Int)? = null,
    private val retrySend: ((Int, ByteArray) -> Int)? = null,
    private val preparedSend: ((Int, Int, () -> ByteArray?) -> Int)? = null,
    private val nativeLane: (local.androidrelay.companion.protocolv2.V2RecordKind) -> Int = { 0 }) {
    private data class Entry(val bytes: ByteArray, val reserved: Int, val priority: RelaySendPriority, val at: Long, val key: String?,
        val prepare: ((ByteArray, Long) -> ByteArray)?, val media: Boolean = false, val live: (() -> Boolean)? = null, val admitted: (() -> Unit)? = null, val commitGate: (((() -> Boolean) -> Boolean))? = null, val prepareGate: (((() -> Boolean) -> Boolean))? = null, val requeue: (() -> Unit)? = null, val video: Boolean = false, val videoEnd: Boolean = false,
        val lane: Int = 0, val retryCommitGate: (((() -> Int) -> Int))? = null)
    private val retrying = linkedMapOf<Int, Entry>()
    private val control = ArrayDeque<Entry>()
    private val media = ArrayDeque<Entry>()
    private val events = ArrayDeque<Entry>()
    private val replies = ArrayDeque<Entry>()
    private val bulk = ArrayDeque<Entry>()
    private val snapshots = linkedMapOf<String, Entry>()
    private var bytes = 0
    private var mediaBytes = 0
    private var videoEntries = 0
    private var closed = false
    private val draining = java.util.concurrent.atomic.AtomicBoolean()
    @get:Synchronized val queuedBytes get() = bytes
    @get:Synchronized val isClosed get() = closed
    @get:Synchronized val pending get() = !closed && bytes > 0
    @get:Synchronized val expiringMediaPending get() = !closed && media.any { it.video }

    fun offer(packet: PathManager.Packet): Boolean {
        val live = { packet.session.canSend(packet.kind) && packet.live() }
        val lane = nativeLane(packet.kind)
        val prepare: (ByteArray, Long) -> ByteArray = { bytes, age ->
            packet.session.seal(packet.prepared, packet.kind, age, packet.requiresPrimary)
        }
        val requeue = { if (packet.kind != local.androidrelay.companion.protocolv2.V2RecordKind.PEER_SIGNAL)
            packet.session.paths?.requeue(packet.copy(admissionLive = { true })); Unit }
        val afterSend = {
            packet.session.takeRekeyNotice()?.let { notice ->
                offer(notice,
                    RelaySendPriority.INPUT_CONTROL, overhead = 72, live = { !packet.session.closed },
                    prepare = { plaintext, _ -> packet.session.seal(plaintext, local.androidrelay.companion.protocolv2.V2RecordKind.REKEY) })
            }
            Unit
        }
        packet.input?.let { return offerInput(packet.bytes, it, live, requeue, afterSend, lane, prepare) }
        packet.video?.let { video ->
            return offer(packet.bytes, RelaySendPriority.SCREEN_AUDIO, overhead = 72,
                live = { live() && video.live(mediaDeadlineNs) }, requeue = { video.drop() },
                admitted = { video.admitted(); afterSend() }, video = true, lane = lane, prepare = prepare)
        }
        if (packet.videoEnd) return offer(packet.bytes, RelaySendPriority.SCREEN_AUDIO, overhead = 72,
            live = live, requeue = requeue, admitted = afterSend, videoEnd = true, lane = lane, prepare = prepare)
        packet.deadline?.let { deadline ->
            val result = IndependentExpiringSend(live, clock = mediaClock, deadlineNs = mediaDeadlineNs).send(deadline, live, { packet.bytes }) { bytes ->
                trySendMedia(bytes, 72, deadline, live, clock = mediaClock, prepare = prepare)
            }
            if (result == IndependentExpiryResult.ACCEPTED) afterSend()
            return result == IndependentExpiryResult.ACCEPTED
        }
        if (packet.kind == local.androidrelay.companion.protocolv2.V2RecordKind.SCREEN_DATA)
            return offerMedia(packet.bytes, 72, prepare, live, requeue, afterSend, packet.admissionLive, lane)
        return offer(packet.bytes, packet.priority, packet.key, 72, live,
            prepareGate = local.androidrelay.companion.notifications.NotificationPrivacySettings.emissionGate(packet.prepared.requiresGate),
            requeue = requeue, admitted = afterSend, lane = lane, prepare = prepare)
    }

    fun trySendMedia(frame: ByteArray, overhead: Int, deadline: IndependentAUDeadline,
        live: () -> Boolean, clock: () -> Long = System::nanoTime,
        prepare: (ByteArray, Long) -> ByteArray): Int {
        require(overhead in 0..1024 && frame.isNotEmpty() && frame.size + overhead <= mediaBudget)
        if (!draining.compareAndSet(false, true)) return -3
        try {
            val entry = synchronized(this) {
                if (closed || !live()) return -1
                val reserved = frame.size + overhead
                if (control.isNotEmpty() || media.isNotEmpty() || buffered() + reserved > mediaBudget ||
                    !physicalAdmission(reserved) || deadline.expired(clock())) return -3
                Entry(frame, reserved, RelaySendPriority.SCREEN_AUDIO, now(), null, prepare, media = true, live = live)
            }
            return transmit(entry, retainOnFull = false)
        } finally { draining.set(false) }
    }

    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    fun offerMedia(frame: ByteArray, overhead: Int, prepare: (ByteArray, Long) -> ByteArray): Boolean =
        offerMedia(frame, overhead, prepare, null)
    fun offerMedia(frame: ByteArray, overhead: Int, prepare: (ByteArray, Long) -> ByteArray,
        live: (() -> Boolean)?, requeue: (() -> Unit)? = null, admitted: (() -> Unit)? = null,
        admissionLive: () -> Boolean = { true }, lane: Int = 0): Boolean {
        require(overhead in 0..1024)
        if (frame.size + overhead > mediaBudget) return false
        val evicted = mutableListOf<Entry>()
        val accepted = synchronized(this) {
            val deadline = System.nanoTime() + 1_000_000_000L
            while (!closed) {
                if (live?.invoke() == false || !admissionLive()) return@synchronized false
                if (enqueue(frame, RelaySendPriority.SCREEN_AUDIO, null, overhead, prepare, media = true,
                    live = live, admitted = admitted, requeue = requeue, lane = lane, evicted = evicted)) return@synchronized true
                val remaining = deadline - System.nanoTime()
                if (live == null && remaining <= 0) { mediaTimeout(); return@synchronized false }
                try { (this as java.lang.Object).wait(if (live != null) 0L else maxOf(1, remaining / 1_000_000)) }
                catch (_: InterruptedException) { Thread.currentThread().interrupt(); return@synchronized false }
            }
            false
        }
        evicted.forEach { it.requeue?.invoke() }
        if (accepted) wake()
        return accepted
    }

    fun offer(frame: ByteArray, priority: RelaySendPriority, key: String? = null, overhead: Int = 0,
        live: (() -> Boolean)? = null, admitted: (() -> Unit)? = null, commitGate: (((() -> Boolean) -> Boolean))? = null,
        prepareGate: (((() -> Boolean) -> Boolean))? = null, requeue: (() -> Unit)? = null, video: Boolean = false, videoEnd: Boolean = false,
        lane: Int = 0, retryCommitGate: (((() -> Int) -> Int))? = null,
        prepare: ((ByteArray, Long) -> ByteArray)? = null): Boolean {
        val evicted = mutableListOf<Entry>()
        val accepted = synchronized(this) { enqueue(frame, priority, key, overhead, prepare, media = false, live = live,
            admitted = admitted, commitGate = commitGate, prepareGate = prepareGate, requeue = requeue,
            video = video, videoEnd = videoEnd, lane = lane, retryCommitGate = retryCommitGate, evicted = evicted) }
        evicted.forEach { it.requeue?.invoke() }
        if (accepted) wake()
        return accepted
    }

    fun offerInput(frame: ByteArray, admission: local.androidrelay.companion.maccontrol.MacTrackpadAdmission,
        live: () -> Boolean, requeue: (() -> Unit)? = null, admitted: (() -> Unit)? = null,
        lane: Int = 0,
        prepare: (ByteArray, Long) -> ByteArray): Boolean =
        offer(frame, RelaySendPriority.INPUT_CONTROL, overhead = 72,
            live = { admission.live && live() }, admitted = admitted,
            commitGate = if (retrySend == null && preparedSend == null) admission::commit else null,
            retryCommitGate = if (retrySend != null || preparedSend != null) admission::tryCommit else null, lane = lane,
            requeue = requeue, prepare = prepare)

    private val mediaBudget get() = minOf(64 * 1024, limit / 2)
    private fun enqueue(frame: ByteArray, priority: RelaySendPriority, key: String?, overhead: Int,
        prepare: ((ByteArray, Long) -> ByteArray)?, media: Boolean, live: (() -> Boolean)?, admitted: (() -> Unit)? = null, commitGate: (((() -> Boolean) -> Boolean))? = null, prepareGate: (((() -> Boolean) -> Boolean))? = null, requeue: (() -> Unit)? = null, video: Boolean = false, videoEnd: Boolean = false, lane: Int = 0, retryCommitGate: (((() -> Int) -> Int))? = null, evicted: MutableList<Entry>): Boolean {
        if (closed) return false
        require(frame.isNotEmpty())
        val expired = control.filter { (it.commitGate != null || it.retryCommitGate != null) && it.live?.invoke() == false }
        expired.forEach { control.remove(it); release(it) }
        val previous = if (priority == RelaySendPriority.SNAPSHOT) snapshots[key] else null
        require(overhead in 0..1024)
        val reserved = frame.size + overhead
        val budget = if (priority in listOf(RelaySendPriority.INPUT_CONTROL, RelaySendPriority.EVENT, RelaySendPriority.REPLY)) limit else limit / 2
        fun count() = control.size + this.media.size + events.size + replies.size + bulk.size + snapshots.size + retrying.size
        fun nextBytes() = bytes - (previous?.reserved ?: 0) + reserved
        if (video && videoEntries >= 256 / 2) return false
        if (!video && nextBytes() - this.media.sumOf { if (it.video) it.reserved else 0 } <= budget) {
            while (nextBytes() > budget || count() >= 256) {
                val victim = this.media.lastOrNull { it.video } ?: break
                this.media.remove(victim); bytes -= victim.reserved; videoEntries--; evicted.add(victim)
            }
        }
        if (nextBytes() > budget || (media && mediaBytes + reserved > mediaBudget) || count() >= 256) {
            return false
        }
        val entry = Entry(frame, reserved, priority, now(), key, prepare, media, live, admitted, commitGate, prepareGate, requeue, video, videoEnd, lane, retryCommitGate)
        when (priority) {
            RelaySendPriority.INPUT_CONTROL -> if (key == FIND_STOP_KEY) control.addFirst(entry) else control.add(entry)
            RelaySendPriority.SCREEN_AUDIO -> this.media.add(entry)
            RelaySendPriority.EVENT -> events.add(entry)
            RelaySendPriority.REPLY -> replies.add(entry)
            RelaySendPriority.SNAPSHOT -> snapshots[requireNotNull(key)] = entry
            RelaySendPriority.BULK -> bulk.add(entry)
        }
        bytes = nextBytes()
        if (media) mediaBytes += reserved
        if (video) videoEntries++
        return true
    }

    fun drain() {
        if (!draining.compareAndSet(false, true)) return
        try {
            retryBlocked()
            while (drainOne()) { }
        } finally { draining.set(false) }
    }
    private fun drainOne(skipVideo: Boolean = false): Boolean {
        val heads = synchronized(this) {
            if (closed) return false
            listOfNotNull(control.peek(), media.peek(), events.peek(), replies.peek(), snapshots.values.firstOrNull(), bulk.peek())
        }
        val candidate = heads.firstOrNull { candidate ->
            if (candidate.live?.invoke() == false) return@firstOrNull true
            if (synchronized(this) { retrying.containsKey(candidate.lane) }) return@firstOrNull false
            val ceiling = if (candidate.media) 64 * 1024
                else if (candidate.priority in listOf(RelaySendPriority.INPUT_CONTROL, RelaySendPriority.EVENT, RelaySendPriority.REPLY)) 2 * 1024 * 1024
                else maxOf(32 * 1024, candidate.reserved)
            (buffered() + candidate.reserved <= ceiling && physicalAdmission(candidate.reserved) &&
                    (!(candidate.video || candidate.videoEnd) || (!skipVideo && videoSend?.invoke(candidate.reserved, { null }) != -3)))
        } ?: return false
        val entry = synchronized(this) {
            if (closed) return false
            val head = when (candidate.priority) {
                RelaySendPriority.INPUT_CONTROL -> control.peek()
                RelaySendPriority.SCREEN_AUDIO -> media.peek()
                RelaySendPriority.EVENT -> events.peek()
                RelaySendPriority.REPLY -> replies.peek()
                RelaySendPriority.SNAPSHOT -> snapshots[candidate.key]
                RelaySendPriority.BULK -> bulk.peek()
            }
            if (head !== candidate) return true
            when (candidate.priority) {
                RelaySendPriority.INPUT_CONTROL -> control.remove()
                RelaySendPriority.SCREEN_AUDIO -> media.remove()
                RelaySendPriority.EVENT -> events.remove()
                RelaySendPriority.REPLY -> replies.remove()
                RelaySendPriority.SNAPSHOT -> snapshots.remove(candidate.key)
                RelaySendPriority.BULK -> bulk.remove()
            }
            candidate
        }
        if ((entry.video || entry.videoEnd) && videoSend != null && entry.live?.invoke() != false) {
            val result = try { videoSend(entry.reserved) { prepare(entry) } } catch (_: Exception) { -1 }
            if (result == -3) {
                val queued = synchronized(this) { if (closed) false else { media.addFirst(entry); true } }
                if (!queued) entry.requeue?.invoke()
                return drainOne(skipVideo = true)
            }
            if (result < 0) { retire("egress_rejected", entry); return false }
            if (result == 0) try { entry.admitted?.invoke() } catch (_: Exception) { }
        } else when (transmit(entry)) {
            -3 -> return true
            0 -> Unit
            else -> return false
        }
        release(entry)
        return true
    }
    private fun transmit(entry: Entry, retainOnFull: Boolean = true): Int {
        val result = entry.retryCommitGate?.invoke { transmitCommitted(entry, retainOnFull) }
            ?: entry.commitGate?.let { gate -> if (gate { transmitCommitted(entry, retainOnFull) >= 0 }) 0 else -1 }
            ?: transmitCommitted(entry, retainOnFull)
        return if (result == 1) 0 else result
    }
    private fun transmitCommitted(entry: Entry, retainOnFull: Boolean): Int {
        if (entry.live?.invoke() == false) return 1
        val result = try { preparedSend?.invoke(entry.lane, entry.reserved) { prepare(entry) }
            ?: run {
                val prepared = prepare(entry) ?: return 1
                retrySend?.invoke(entry.lane, prepared) ?: if (send(prepared)) 0 else -1
            } }
            catch (_: Exception) { -1 }
        if (result == 1) return 1
        if (result == -3 && (retrySend != null || preparedSend != null)) {
            if (retainOnFull) {
                val retained = synchronized(this) {
                    if (closed) false else { retrying[entry.lane] = entry; true }
                }
                if (!retained) entry.requeue?.invoke()
            }
            return -3
        }
        if (result != 0) { retire("egress_rejected", entry); return -1 }
        try { entry.admitted?.invoke() } catch (_: Exception) { }
        return 0
    }
    private fun retryBlocked() {
        val lanes = synchronized(this) { retrying.keys.toList() }
        for (lane in lanes) {
            val retry = synchronized(this) { if (closed) null else retrying.remove(lane) } ?: continue
            when (transmit(retry)) {
                0 -> release(retry)
                -3 -> Unit
                else -> return
            }
        }
    }
    private fun prepare(entry: Entry): ByteArray? {
        if (entry.live?.invoke() == false) return null
        var encoded: ByteArray? = null
        val prepare = { encoded = entry.prepare?.invoke(entry.bytes, (now() - entry.at).coerceAtLeast(0)) ?: entry.bytes; true }
        try { entry.prepareGate?.invoke(prepare) ?: prepare() } catch (_: Exception) { return null }
        val prepared = encoded ?: return null
        if (entry.live?.invoke() == false || prepared.size > entry.reserved) return null
        return prepared
    }
    private fun release(entry: Entry) = synchronized(this) {
        if (!closed) {
            bytes -= entry.reserved
            if (entry.media) mediaBytes -= entry.reserved
            if (entry.video) videoEntries--
        }
        capacityChanged()
    }
    fun close() = retire(null, null)
    fun wakeSenders() = synchronized(this) { capacityChanged() }
    private fun retire(reason: String?, first: Entry?) {
        var notifyFailure = false
        val pending = synchronized(this) {
            if (closed) return@synchronized listOfNotNull(first)
            closed = true
            notifyFailure = true
            val pending = listOfNotNull(first) + retrying.values + control.toList() + media.toList() + events.toList() + replies.toList() + snapshots.values.toList() + bulk.toList()
            retrying.clear()
            control.clear(); media.clear(); events.clear(); replies.clear(); snapshots.clear(); bulk.clear()
            bytes = 0; mediaBytes = 0; videoEntries = 0; capacityChanged()
            pending
        }
        if (notifyFailure) reason?.let(failed)
        pending.forEach { it.requeue?.invoke() }
    }
    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    private fun capacityChanged() { (this as java.lang.Object).notifyAll() }
}
