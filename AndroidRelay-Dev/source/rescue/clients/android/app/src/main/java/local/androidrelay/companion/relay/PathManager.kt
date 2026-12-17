package local.androidrelay.companion.relay

import android.os.SystemClock
import local.androidrelay.companion.maccontrol.MacTrackpadAdmission
import local.androidrelay.companion.protocolv2.*
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

internal class PathManager(private val now: () -> Long = SystemClock::elapsedRealtime,
    private val activity: () -> Boolean = {
        val status = local.androidrelay.companion.product.ProductRuntime
        status.mirrorOpen || (status.macActive && !status.macLowPower)
    },
    private val schedule: (Long, () -> Unit) -> (() -> Unit) = { delay, task ->
        val future = timer.schedule(task, delay, TimeUnit.MILLISECONDS)
        val cancel: () -> Unit = { future.cancel(false); Unit }
        cancel
    }) {
    enum class Kind(val heartbeatMs: Long) {
        USB(1_000), LAN(1_000), WIRELESS_ADB(1_000), RELAY_DIRECT(5_000), RELAY_WSS(5_000);
        fun interval(active: Boolean): Long = if (active) heartbeatMs else if (heartbeatMs == 1_000L) 5_000 else 15_000
    }
    data class Packet(val session: RelayPhoneSession, val bytes: ByteArray, val kind: V2RecordKind,
        val priority: RelaySendPriority = RelaySendPriority.record(kind), val key: String? = null,
        val input: MacTrackpadAdmission? = null,
        val deadline: IndependentAUDeadline? = null, val live: () -> Boolean = { true },
        val waitForPath: Boolean = true,
        val prepared: RelayQueuedObservation.Prepared = RelayQueuedObservation.Prepared(bytes, kind),
        val requiresPrimary: Boolean = false, val video: ResumableVideo.Admission? = null, val videoEnd: Boolean = false,
        val admissionLive: () -> Boolean = { true })
    private class Carrier(val id: String, val kind: Kind, val send: (Packet) -> Boolean,
        val close: () -> Unit, var nextPing: Long, val wakeSenders: () -> Unit, val heartbeatMs: Long?) {
        var session: RelayPhoneSession? = null
        var since = 0L
        var received = 0L
        var lastPing: Long? = null
        var promotionPending = false
    }
    private val carriers = linkedMapOf<String, Carrier>()
    private val failedAt = mutableMapOf<Kind, Long>()
    @Volatile var session: RelayPhoneSession? = null
        private set
    private val helperOwnerID = java.util.UUID.randomUUID().toString()
    private var helperLossRevision = 0L
    @Volatile var current: String? = null
        private set(value) { if(field!=null && value==null) helperLossRevision++;field=value }
    @Volatile private var selection = 0L
    val kind: Kind? get() = synchronized(this) { carriers[current]?.kind }
    private var absentSince: Long? = null
    private var selectedAt = 0L
    private var workUntil = Long.MIN_VALUE
    private var wasActive = false
    private var activatedAt = Long.MIN_VALUE
    private fun noteWork(kind: V2RecordKind?, time: Long) {
        if (kind != null && kind != V2RecordKind.PING && kind != V2RecordKind.PONG) workUntil = time + 5_000
    }
    private fun refreshActivity(time: Long): Boolean {
        val active = activity() || time < workUntil
        if (active == wasActive) return false
        wasActive = active
        if (active) activatedAt = time
        carriers[current]?.let { carrier ->
            carrier.nextPing = if (active) minOf(carrier.nextPing, time)
                else carrier.lastPing?.let { it + interval(carrier) } ?: time
        }
        return true
    }
    private fun interval(carrier: Carrier) = if (wasActive && carrier.id == current)
        carrier.heartbeatMs ?: carrier.kind.interval(true) else if (carrier.heartbeatMs != null) 5_000 else carrier.kind.interval(false)
    private fun receivedDeadline(carrier: Carrier): Long {
        val active = wasActive && carrier.id == current
        val evidence = if (active) maxOf(carrier.received, selectedAt, activatedAt) else carrier.received
        return evidence + (if (active || carrier.heartbeatMs == null) 3 else 2) * interval(carrier)
    }
    private var sequence = 0L
    private var peerControlRoute: String? = null
    private var peerControlCounter: ULong? = null
    private var peerControlAt = 0L
    private var cancelTick: (() -> Unit)? = null
    private val pending = java.util.ArrayDeque<Packet>()
    private var flushing = false

    fun add(id: String, kind: Kind, send: (Packet) -> Boolean, close: () -> Unit, wakeSenders: () -> Unit = {}, heartbeatMs: Long? = null) {
        synchronized(this) {
            carriers[id] = Carrier(id, kind, send, close, now(), wakeSenders, heartbeatMs)
            arm()
        }
    }

    fun activate(value: RelayPhoneSession) {
        synchronized(this) {
            if (session !== value) {
                session = value
                current = null
                absentSince = now()
                workUntil = Long.MIN_VALUE; wasActive = false; activatedAt = Long.MIN_VALUE
                pending.clear(); peerControlRoute = null; peerControlCounter = null
                carriers.values.forEach { it.nextPing = now(); it.lastPing = null }
                arm()
            }
        }
    }

    fun activate(value: RelayPhoneSession, route: String) {
        activate(value)
        received(route, value)
    }

    fun received(id: String, value: RelayPhoneSession, controlCounter: ULong? = null, carrierTraffic: Boolean = true,
        recordKind: V2RecordKind? = null) {
        val changed = synchronized(this) {
            if (session !== value) return
            val carrier = carriers[id] ?: return
            val time = now()
            noteWork(recordKind, time)
            val newProof = carrierTraffic && carrier.session !== value
            if (newProof) {
                carrier.session = value; carrier.since = time
                carrier.promotionPending = carriers[current]?.let {
                    carrier.kind.ordinal < it.kind.ordinal && !promotionAllowed(carrier, time)
                } == true
            }
            if (carrierTraffic) carrier.received = time
            if (controlCounter != null && (peerControlCounter == null || controlCounter > peerControlCounter!!)) {
                if (peerControlRoute != id) peerControlAt = time
                peerControlCounter = controlCounter; peerControlRoute = id
            } else if (newProof && carriers[peerControlRoute]?.let { carrier.kind.ordinal < it.kind.ordinal } == true) {
                peerControlRoute = null
            }
            choose(time).also { arm() }
        }
        if (changed) { wakeSenders(); value.routeChanged() }
        flush()
    }

    fun remove(id: String) {
        val changed = synchronized(this) {
            carriers.remove(id)?.let { failedAt[it.kind] = now() }
            choose(now()).also { arm() }
        }
        if (changed) { wakeSenders(); session?.routeChanged() }
        flush()
    }

    fun isLive(id: String): Boolean = synchronized(this) {
        val carrier = carriers[id] ?: return false
        if (refreshActivity(now())) arm()
        session?.ready == true && carrier.session === session && now() < receivedDeadline(carrier)
    }
    fun helperLiveKinds(): List<String> = synchronized(this) {
        carriers.values.filter { isLive(it.id) }.map { it.kind.name }.distinct().sorted()
    }
    internal data class HelperConnectionState(val evidence:String?,val lossRevision:Long,val ownerID:String)
    fun helperConnectionState(): HelperConnectionState = synchronized(this) {
        HelperConnectionState(carriers.values.filter { isLive(it.id) }.maxByOrNull { it.received }?.let { "${it.id}:${it.received}" },helperLossRevision,helperOwnerID)
    }
    fun isCurrent(id: String) = current == id
    fun contentReadCost(id: String, owner: RelayPhoneSession): local.androidrelay.companion.product.ContentReadCost = synchronized(this) {
        val carrier = carriers[id]
        if (session !== owner || carrier?.session !== owner || !isLive(id))
            return@synchronized local.androidrelay.companion.product.ContentReadCost.UNKNOWN
        when (carrier.kind) {
            Kind.USB, Kind.LAN, Kind.WIRELESS_ADB -> local.androidrelay.companion.product.ContentReadCost.LOCAL
            Kind.RELAY_DIRECT, Kind.RELAY_WSS -> local.androidrelay.companion.product.ContentReadCost.INTERNET
        }
    }
    fun wakeSenders() {
        val wakes = synchronized(this) {
            (this as java.lang.Object).notifyAll()
            carriers.values.map { it.wakeSenders }
        }
        wakes.forEach { it() }
    }
    fun send(packet: Packet): Boolean {
        val (carrier, selected) = synchronized(this) {
            if (session !== packet.session || !packet.session.canSend(packet.kind) || !packet.live() || !packet.admissionLive()) return false
            noteWork(packet.kind, now())
            if (refreshActivity(now())) arm()
            if (current == null) {
                if (packet.video != null || packet.deadline != null || !packet.waitForPath) return false
                if (packet.kind == V2RecordKind.SCREEN_DATA) {
                    while (current == null && session === packet.session && packet.session.canSend(packet.kind) && packet.live() && packet.admissionLive()) {
                        try { (this as java.lang.Object).wait() }
                        catch (_: InterruptedException) { Thread.currentThread().interrupt(); return false }
                    }
                } else { return retain(packet) }
            }
            (carriers[current] ?: return false) to selection
        }
        if (!packet.live() || !packet.admissionLive() || packet.video?.live() == false) return false
        val routed = if (packet.video == null) packet else packet.copy(live = {
            if (selection != selected || current != carrier.id) { packet.video.drop(); false } else packet.live()
        })
        if (carrier.send(routed)) return true
        return if (current != carrier.id) send(packet) else false
    }
    fun requeue(packet: Packet) {
        val accepted = synchronized(this) {
            if (session !== packet.session || !packet.session.canSend(packet.kind) || !packet.live()) return
            retain(packet)
        }
        if (!accepted) { packet.session.fail("egress_rejected"); return }
        flush()
    }
    private fun retain(packet: Packet): Boolean {
        val previous = if (packet.priority == RelaySendPriority.SNAPSHOT && packet.key != null)
            pending.firstOrNull { it.priority == packet.priority && it.key == packet.key } else null
        val bytes = pending.sumOf { it.bytes.size.toLong() + 72 } - (previous?.let { it.bytes.size + 72 } ?: 0)
        if (bytes + packet.bytes.size + 72 > 4L * 1024 * 1024 || pending.size - (if (previous == null) 0 else 1) >= 256) return false
        if (previous != null) pending.remove(previous)
        pending.add(packet)
        return true
    }
    private fun flush() {
        synchronized(this) {
            if (current == null || flushing) return
            flushing = true
        }
        try {
            while (true) {
                val packet = synchronized(this) { if (current == null) null else pending.peekFirst() } ?: break
                if (session !== packet.session || !packet.session.canSend(packet.kind) || !packet.live()) {
                    synchronized(this) { pending.remove(packet) }; continue
                }
                if (!send(packet.copy(waitForPath = false))) break
                synchronized(this) { pending.remove(packet) }
            }
        } finally {
            synchronized(this) { flushing = false; (this as java.lang.Object).notifyAll() }
        }
    }

    fun probeNow() {
        synchronized(this) { cancelTick?.invoke(); cancelTick = null; carriers.values.forEach { it.nextPing = now() } }
        tick()
    }

    private fun promotionAllowed(carrier: Carrier, time: Long): Boolean {
        val failed = failedAt[carrier.kind] ?: return true
        return time - failed >= 10_000 || time - carrier.since >= if (carrier.kind == Kind.USB) 1_000 else 2_000
    }

    fun tick() {
        val probes = mutableListOf<Pair<Carrier, Packet>>()
        val down = mutableListOf<Carrier>()
        var expired: RelayPhoneSession? = null
        val changed = synchronized(this) {
            cancelTick = null
            val time = now()
            refreshActivity(time)
            val active = session
            if (active?.ready == true) {
                carriers.values.toList().forEach { carrier ->
                    if (carrier.session === active && time >= receivedDeadline(carrier)) {
                        carriers.remove(carrier.id); failedAt[carrier.kind] = time; down.add(carrier)
                    } else if (time >= carrier.nextPing) {
                        carrier.lastPing = time
                        carrier.nextPing = time + interval(carrier)
                        probes.add(carrier to Packet(active, V2JSON.encode(V2Ping(sequence = (++sequence).toString())), V2RecordKind.PING))
                    }
                }
            }
            val switched = choose(time)
            if (active != null && absentSince?.let { time - it >= 20_000 } == true) {
                expired = active; session = null; current = null; absentSince = null
                pending.clear(); (this as java.lang.Object).notifyAll()
            }
            arm()
            switched
        }
        down.forEach { it.close() }
        if (changed) { wakeSenders(); session?.routeChanged() }
        flush()
        probes.forEach { (carrier, packet) -> carrier.send(packet) }
        expired?.fail("no_carrier")
    }

    private fun choose(time: Long): Boolean {
        val available = carriers.values.filter { it.session === session && session?.canSend(V2RecordKind.PRODUCT_REPLY) == true }
        val currentIsLive = available.any { it.id == current }
        val best = available.filter { !currentIsLive || it.id == current || promotionAllowed(it, time) }
            .minByOrNull { it.kind.ordinal }
        val pinned = available.firstOrNull { it.id == peerControlRoute }
        val promoted = best?.takeIf { pinned != null && it.kind.ordinal < pinned.kind.ordinal &&
            (it.promotionPending || it.received >= peerControlAt + 1_000) }
        val next = promoted ?: pinned ?: best
        available.filter { it.promotionPending && promotionAllowed(it, time) }.forEach { it.promotionPending = false }
        next?.promotionPending = false
        val changed = current != next?.id
        current = next?.id
        if (changed) {
            selection++
            selectedAt = time
            next?.nextPing = time
        }
        if (next != null) absentSince = null else if (session != null && absentSince == null) absentSince = time
        return changed
    }

    private fun arm() {
        cancelTick?.invoke(); cancelTick = null
        if (session?.ready != true) return
        val time = now()
        refreshActivity(time)
        val deadlines = carriers.values.map { it.nextPing }.toMutableList()
        carriers.values.filter { it.session === session }.forEach { deadlines.add(receivedDeadline(it)) }
        carriers.values.filter { it.session === session && it.id != current && !promotionAllowed(it, time) }
            .forEach { deadlines.add(it.since + if (it.kind == Kind.USB) 1_000 else 2_000) }
        absentSince?.let { deadlines.add(it + 20_000) }
        if (workUntil > time) deadlines.add(workUntil)
        deadlines.minOrNull()?.let { cancelTick = schedule((it - time).coerceAtLeast(1)) { tick() } }
    }

    fun forget(value: RelayPhoneSession) = synchronized(this) {
        if (session === value) {
            session = null; current = null; absentSince = null; pending.clear(); peerControlRoute = null; peerControlCounter = null
            cancelTick?.invoke(); cancelTick = null; (this as java.lang.Object).notifyAll()
        }
    }
    fun retry() {
        var changed = false
        var active: RelayPhoneSession? = null
        val old = synchronized(this) {
            changed = current != null
            active = session
            current = null
            if (active != null && absentSince == null) absentSince = now()
            (this as java.lang.Object).notifyAll()
            carriers.values.toList().also { carriers.clear(); arm() }
        }
        if (changed) active?.routeChanged()
        old.forEach { runCatching { it.close() } }
    }
    fun close() {
        val old = synchronized(this) {
            cancelTick?.invoke(); cancelTick = null
            session = null; current = null; absentSince = null; pending.clear(); peerControlRoute = null; peerControlCounter = null
            (this as java.lang.Object).notifyAll()
            carriers.values.toList().also { carriers.clear() }
        }
        old.forEach { it.close() }
    }
    companion object {
        private val timer = Executors.newSingleThreadScheduledExecutor { Thread(it, "relay-paths").apply { isDaemon = true } }
    }
}
