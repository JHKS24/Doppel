package local.androidrelay.companion.maccontrol

import java.util.UUID
import local.androidrelay.companion.maccontrol.MacFindInput.Operation

internal enum class MacFindNotice {
    STOPPED, CANCELLED, MISSED, STOP_OFFLINE, DISABLED, UNSUPPORTED, SOUND_OFF, CALL, OUTPUT, FAILED
}

internal class MacFindSession(
    private val now: () -> Long,
    private val later: (Long, () -> Unit) -> (() -> Unit),
    private val send: (String, MacControlCommand) -> Boolean,
    private val inCall: () -> Boolean,
    private val pendingStop: (String) -> MacFindStop?,
    private val save: (MacFindMemory?) -> Unit,
    private val changed: (MacFindNotice?) -> Unit,
) {
    companion object {
        const val HOLD_MS = 30 * 60_000L
        const val STOP_RETRY_MS = 700L
    }

    @Volatile var memory: MacFindMemory? = null
        private set(value) {
            if (field == value) return
            field = value
            save(value)
        }
    var online = false
        private set
    private var revision = -1L
    private var lidRevision = -1L
    private var watchID: String? = null
    private var startID: String? = null
    private val stopIDs = mutableSetOf<String>()
    private val retired = LinkedHashSet<String>()
    private var stopTimer: (() -> Unit)? = null
    private var startTimer: (() -> Unit)? = null
    private var watchTimer: (() -> Unit)? = null
    private var expiry: (() -> Unit)? = null
    private var stoppingOffline = false
    var notice: MacFindNotice? = null
        private set

    fun select(pairing: String?, restored: MacFindMemory? = null) {
        if (memory?.pairing == pairing) return
        clearRoute()
        expiry?.invoke()
        expiry = null
        retired.clear()
        notice = null
        stoppingOffline = false
        memory = pairing?.takeIf { it.isNotBlank() }?.let { id ->
            restored?.takeIf { it.pairing == id } ?: MacFindMemory(id, stop = pendingStop(id))
        }
        memory?.stop?.let { retire(it.token) }
        expire()
        publish()
    }

    fun connect(pairing: String, modern: Boolean, reachable: Boolean = true) {
        if (memory?.pairing != pairing) select(pairing)
        val current = memory ?: return
        clearRoute()
        memory = if (modern) current.copy(modern = true, supported = true,
            job = current.job?.let { if (!current.modern && it.waiting) it.copy(displayOnly = true) else it })
        else current.copy(modern = false, lid = MacFindLid.UNKNOWN, library = MacFindLibrary(), soundEnabled = true)
        route(reachable)
    }

    private fun clearRoute() {
        online = false
        startTimer?.invoke()
        stopTimer?.invoke()
        watchTimer?.invoke()
        startID = null
        watchID = null
        stopIDs.clear()
        revision = -1L
        lidRevision = -1L
    }

    fun route(available: Boolean) {
        if (!available) {
            clearRoute()
            val current = memory ?: return
            memory = current.copy(job = current.job?.offline())
            if (current.stop != null) stopOffline()
            publish()
            return
        }
        if (online || memory == null) return
        online = true
        expire()
        if (stopIDs.isEmpty()) sendStop()
        sendStart()
        watch()
        publish()
    }

    fun confirm(pairing: String, sound: String? = null) {
        expire()
        val current = memory ?: return
        if (current.pairing != pairing || current.job != null) return
        if (current.enabled == false) return publish(MacFindNotice.DISABLED)
        if (current.supported == false) return publish(MacFindNotice.UNSUPPORTED)
        notice = null
        memory = current.copy(job = MacFindJob(uuid(), MacFindScene.WAITING, now() + HOLD_MS,
            sound = sound?.takeIf { current.modern && current.library.contains(it) },
            displayOnly = current.modern && !current.soundEnabled))
        sendStart()
        armExpiry()
        publish()
    }

    fun stop(expectedPairing: String? = null, expectedToken: String? = null) {
        val current = memory ?: return
        val job = current.job ?: return
        if (expectedPairing != null && expectedPairing != current.pairing ||
            expectedToken != null && expectedToken != job.token) return
        retire(job.token)
        val stop = if (job.sent) MacFindStop(job.token, now() + MacFindContract.DURATION_MS, job.scene == MacFindScene.NONE) else current.stop
        memory = current.copy(job = null, stop = stop)
        armExpiry()
        if (!job.sent) return publish(MacFindNotice.CANCELLED)
        stopIDs.clear()
        stoppingOffline = false
        notice = null
        publish()
        sendStop()
    }

    fun awaitingDelivery(token: String): Boolean = deliveryLifetime(token) != null

    fun deliveryLifetime(token: String): Long? {
        val job = memory?.job?.takeIf { it.token == token && it.waiting } ?: return null
        return (job.deadline - now()).takeIf { it in 1..HOLD_MS }
            ?.coerceAtMost(MacControlPolicy.requestLifetimeMilliseconds(MacControlAction.FIND_MAC))
    }

    fun sendStart() {
        val current = memory ?: return
        val job = current.job ?: return
        if (!online || !job.waiting) return
        if (job.deadline <= now()) return expire()
        startTimer?.invoke()
        val calling = !job.displayOnly && inCall()
        if ((job.displayOnly || calling) && !current.modern) {
            retire(job.token)
            memory = current.copy(job = null)
            armExpiry()
            return publish(MacFindNotice.UNSUPPORTED)
        }
        val id = uuid()
        startID = id
        val sound = when {
            job.displayOnly || calling -> MacFindInput(Operation.DISPLAY)
            current.modern -> MacFindInput(Operation.RING, job.sound)
            else -> null
        }
        val sent = send(id, MacControlCommand(MacControlAction.FIND_MAC, findToken = job.token, findSound = sound))
        if (startID != id) return
        memory = current.copy(job = job.copy(sent = sent || job.sent, reason = if (calling) MacFindSilence.CALL else null,
            scene = if (sent) MacFindScene.CALLING else MacFindScene.WAITING))
        startTimer = later(if (sent) 5_000L else 1_000L) {
            if (id == startID) { sendStart(); publish() }
        }
    }

    private fun sendStop() {
        val stop = memory?.stop ?: return
        if (stop.deadline <= now()) return expire()
        if (!online) return stopOffline()
        stopTimer?.invoke()
        val id = uuid()
        stopIDs += id
        if (!send(id, MacControlCommand(MacControlAction.STOP_FIND_MAC, findToken = stop.token))) stopOffline()
        if (id in stopIDs) stopTimer = later(STOP_RETRY_MS) { if (id in stopIDs) sendStop() }
    }

    private fun stopOffline() {
        if (!stoppingOffline) {
            stoppingOffline = true
            publish(MacFindNotice.STOP_OFFLINE)
        }
    }

    private fun watch() {
        if (!online || memory?.modern != true) return
        watchTimer?.invoke()
        val id = uuid()
        watchID = id
        watchTimer = later(5_000L) { if (watchID == id) watch() }
        send(id, MacControlCommand(MacControlAction.FIND_SOUND, findSound = MacFindInput(Operation.WATCH)))
    }

    fun receive(id: String, reply: MacControlReply?): Boolean {
        refreshTime()
        val current = memory ?: return false
        when {
            id in stopIDs -> {
                if (reply?.ok == true) {
                    stopTimer?.invoke()
                    stopIDs.clear()
                    memory = current.copy(stop = null)
                    if (current.job == null && notice != MacFindNotice.MISSED) publish(ended(current.stop?.silent == true))
                    stoppingOffline = false
                    armExpiry()
                }
            }
            id == watchID -> if (reply?.ok == true && reply.state?.findReport != null) {
                watchTimer?.invoke()
                apply(reply.state)
            }
            id == startID -> {
                val job = current.job ?: return true
                if (reply?.ok == true && reply.state != null) {
                    apply(reply.state, start = true)
                } else if (reply != null) {
                    retire(job.token)
                    memory = current.copy(job = null)
                    armExpiry()
                    publish(when (reply.error) {
                        MacControlRemoteError.PERMISSION_DENIED -> MacFindNotice.DISABLED
                        MacControlRemoteError.UNSUPPORTED -> MacFindNotice.UNSUPPORTED
                        else -> MacFindNotice.FAILED
                    })
                }
            }
            else -> return false
        }
        return true
    }

    fun snapshot(patch: MacControlStatePatch) {
        if (!online || !patch.findMacSupported.present) return
        if (memory?.modern == true && revision >= 0) return
        apply(patch, snapshot = true)
    }

    fun soundUpdated(patch: MacControlStatePatch) {
        if (online && memory?.modern == true && patch.findReport != null) apply(patch)
    }

    private fun apply(patch: MacControlStatePatch, start: Boolean = false, snapshot: Boolean = false) {
        var current = memory ?: return
        val report = patch.findReport
        if (report?.lid != null && report.revision >= lidRevision) {
            lidRevision = report.revision
            memory = current.copy(lid = report.lid)
            current = memory ?: return
        }
        if (report != null && report.revision < revision) {
            publish()
            return
        }
        if (report != null) revision = report.revision
        val job = current.job
        var next = current.copy(supported = patch.findMacSupported.value ?: current.supported,
            enabled = patch.findMacEnabled.value ?: current.enabled, library = report?.library ?: current.library,
            soundEnabled = report?.soundEnabled ?: current.soundEnabled)
        if (job == null && current.stop == null && (next.enabled != current.enabled ||
                next.supported != current.supported || next.soundEnabled != current.soundEnabled)) notice = null
        val token = report?.shownToken ?: patch.findMacToken.value
        var event: MacFindNotice? = null
        if (token != null && token !in retired && token != current.stop?.token && (job == null || job.token == token)) {
            if (report != null || !current.modern && patch.findMacActive.value == true) {
                startID = null
                startTimer?.invoke()
                val remaining = report?.remainingMs ?: 30_000L
                val deadline = now() + remaining
                val same = job != null && !job.waiting
                val reason = if (report?.reason == MacFindSilence.SOUND_OFF && job?.reason == MacFindSilence.CALL)
                    MacFindSilence.CALL else report?.reason
                val scene = if (report?.startedAtMs != null && reason == null) MacFindScene.RINGING else MacFindScene.NONE
                next = next.copy(job = MacFindJob(token, scene,
                    if (same) minOf(job.deadline, deadline) else deadline, sent = true,
                    startedAt = report?.startedAtMs, reason = reason))
                if (!same || reason != job.reason) {
                    notice = null
                    event = when (reason) {
                        MacFindSilence.SOUND_OFF -> MacFindNotice.SOUND_OFF
                        MacFindSilence.CALL -> MacFindNotice.CALL
                        MacFindSilence.OUTPUT -> MacFindNotice.OUTPUT
                        null -> null
                    }
                }
            }
        } else if (job != null && token == null && (start || !job.waiting &&
                (report != null || !current.modern && snapshot && patch.findMacActive.present))) {
            retire(job.token)
            next = next.copy(job = null)
            event = if (start && job.waiting) MacFindNotice.FAILED else ended(job.scene == MacFindScene.NONE)
        }
        memory = next
        armExpiry()
        if (!snapshot || event != null) publish(event)
    }

    private fun ended(silent: Boolean) = if (silent) MacFindNotice.CANCELLED else MacFindNotice.STOPPED

    private fun retire(token: String) {
        retired += token
        if (retired.size > 64) retired.remove(retired.first())
        startTimer?.invoke()
        startID = null
    }

    private fun armExpiry() {
        expiry?.invoke()
        val deadline = listOfNotNull(memory?.job?.deadline, memory?.stop?.deadline).minOrNull() ?: return
        expiry = later((deadline - now()).coerceAtLeast(0)) { expire() }
    }

    fun refreshTime() {
        val current = memory ?: return
        val now = now()
        if (current.job?.let { it.deadline <= now } == true || current.stop?.let { it.deadline <= now } == true) expire()
    }

    private fun expire() {
        val current = memory ?: return
        val now = now()
        val job = current.job
        val stop = current.stop
        var event: MacFindNotice? = null
        if (stop != null && stop.deadline - now !in 1..MacFindContract.DURATION_MS) {
            stopIDs.clear()
            stopTimer?.invoke()
            memory = current.copy(stop = null)
        }
        if (job != null && job.deadline - now !in 1..(if (job.waiting) HOLD_MS else MacFindContract.DURATION_MS)) {
            if (job.waiting && job.sent) {
                stop()
            } else {
                retire(job.token)
                memory = memory?.copy(job = null)
            }
            event = if (job.waiting) MacFindNotice.MISSED else ended(job.scene == MacFindScene.NONE)
        }
        armExpiry()
        if (event != null) publish(event)
    }

    private fun publish(event: MacFindNotice? = null) {
        if (event != null) notice = event
        changed(event)
    }

    fun state(base: MacControlUiState): MacControlUiState {
        val current = memory
        val job = current?.job
        val shown = job?.takeUnless { it.waiting }
        val active = job?.scene == MacFindScene.RINGING
        val report = current?.takeIf { it.modern }?.let {
            MacFindReport(revision.coerceAtLeast(0), it.soundEnabled, it.library, it.lid, shown?.token, shown?.startedAt,
                shown?.let { active -> (active.deadline - now()).coerceAtLeast(0) } ?: 0, shown?.reason)
        }
        return base.copy(findPairingID = current?.pairing, findMacSupported = current?.supported,
            findMacEnabled = current?.enabled, findMacActive = active, findMacToken = job?.token?.takeIf { active },
            findScene = if (shown != null && !active) MacFindScene.DISPLAYED else job?.scene ?: MacFindScene.NONE,
            findLid = current?.lid ?: MacFindLid.UNKNOWN,
            findReport = report, findMessage = notice?.text())
    }

    private fun uuid() = UUID.randomUUID().toString()
}
