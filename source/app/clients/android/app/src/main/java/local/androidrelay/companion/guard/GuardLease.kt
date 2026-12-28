package local.androidrelay.companion.guard

class GuardLease(private val now: () -> Long, private val token: () -> String) {
    enum class Phase { IDLE, PREPARING, VERIFYING, ACTIVE, RELEASED }
    data class Snapshot(val session: String, val phase: Phase, val reason: String,
        val remainingMs: Long, val sequence: Long, val lastReleaseReason: GuardReleaseReason = GuardReleaseReason.NONE)
    private var phase = Phase.IDLE
    private var session = ""
    private var reason = "none"
    private var lastReleaseReason = GuardReleaseReason.NONE
    private var deadline = 0L
    private var lastSequence = 0L

    @Synchronized fun recall(id: String, cause: String) {
        if (phase != Phase.IDLE) return
        session = id; phase = Phase.RELEASED; reason = cause
        lastReleaseReason = GuardReleaseReason.fromWire(cause)
    }
    @Synchronized fun prepare(): Snapshot {
        expire()
        session = token(); phase = Phase.PREPARING; reason = "preparing"
        lastSequence = 0; deadline = now() + PREPARE_MS
        return snapshot()
    }
    @Synchronized fun cover(id: String): Snapshot {
        expire()
        check(id == session && phase == Phase.PREPARING) { "stale_session" }
        phase = Phase.VERIFYING; reason = "verifying"
        deadline = minOf(deadline, now() + VERIFY_MS)
        return snapshot()
    }
    @Synchronized fun arm(id: String, captureExcluded: Boolean, inputReady: Boolean): Snapshot {
        expire()
        check(id == session && phase == Phase.VERIFYING) { "stale_session" }
        check(captureExcluded && inputReady) { "verification_required" }
        phase = Phase.ACTIVE; reason = "protected"; deadline = now() + LEASE_MS
        lastReleaseReason = GuardReleaseReason.NONE
        return snapshot()
    }
    @Synchronized fun pulse(id: String, sequence: Long): Snapshot {
        expire()
        check(id == session && phase == Phase.ACTIVE) { "stale_session" }
        check(sequence > lastSequence && sequence < Long.MAX_VALUE) { "replayed_pulse" }
        lastSequence = sequence; deadline = now() + LEASE_MS
        return snapshot()
    }
    @Synchronized fun renew(id: String): Snapshot {
        expire()
        check(id == session && phase == Phase.ACTIVE) { "stale_session" }
        deadline = now() + LEASE_MS
        return snapshot()
    }
    @Synchronized fun stop(id: String, cause: String): Snapshot {
        if (id == session) release(cause)
        return snapshot()
    }
    @Synchronized fun release(cause: String): Snapshot {
        if (phase == Phase.ACTIVE || phase == Phase.PREPARING || phase == Phase.VERIFYING) {
            phase = Phase.RELEASED; reason = cause; deadline = 0
            lastReleaseReason = GuardReleaseReason.fromWire(cause)
        }
        return snapshot()
    }
    @Synchronized fun snapshot(): Snapshot {
        expire()
        return Snapshot(session, phase, reason,
            if (phase == Phase.ACTIVE || phase == Phase.PREPARING || phase == Phase.VERIFYING) (deadline - now()).coerceAtLeast(0) else 0,
            lastSequence, lastReleaseReason)
    }
    private fun expire() {
        if (phase !in setOf(Phase.PREPARING, Phase.VERIFYING, Phase.ACTIVE) || now() < deadline) return
        reason = if (phase != Phase.ACTIVE) "ui_timeout" else "heartbeat_lost"
        phase = Phase.RELEASED; deadline = 0
        lastReleaseReason = GuardReleaseReason.fromWire(reason)
    }
    companion object {
        const val VERSION = 1
        const val LEASE_MS = 6_000L
        const val VERIFY_MS = 20_000L
        const val PREPARE_MS = 30_000L
    }
}
