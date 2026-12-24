package local.androidrelay.companion.permissions

class PermissionRequestInbox(
    private val supported: (PermissionCategory) -> Boolean,
    private val granted: (PermissionCategory) -> Boolean,
    private val wallNow: () -> Long = System::currentTimeMillis,
    private val monotonicNow: () -> Long = { System.nanoTime() / 1_000_000 },
    private val changed: () -> Unit = {},
    private val featureAllowed: (PermissionCategory) -> Boolean = { true },
) {
    private data class Entry(var record: PermissionRequestRecord, val deadline: Long, val live: () -> Boolean)
    private val entries = mutableListOf<Entry>()
    private data class SessionKey(val pairingID: String, val session: String)
    private data class ReplayFence(val live: () -> Boolean, val seen: MutableSet<String> = mutableSetOf())
    private val replay = mutableMapOf<SessionKey, ReplayFence>()
    @Synchronized fun records(): List<PermissionRequestRecord> { refresh(); return entries.map { it.record } }
    @Synchronized fun receive(input: PermissionRequestInput, owner: PermissionRequestOwner, sessionLive: (() -> Boolean)? = null,
                              live: () -> Boolean): PermissionRequestSnapshot {
        require(input.valid()) { "invalid" }
        refresh()
        val sessionActive = sessionLive ?: { true }
        check(owner.pairingID.isNotEmpty() && owner.session.isNotEmpty() && owner.route.isNotEmpty() && owner.deviceID.isNotEmpty() && live() && sessionActive()) { "expired" }
        if (input.operation == PermissionOperation.CLOCK) return if (supported(input.category))
            PermissionRequestSnapshot(input, PermissionRequestStatus.CANCELLED, wallNow())
            else PermissionRequestSnapshot(input, PermissionRequestStatus.UNSUPPORTED)
        entries.firstOrNull { it.record.request.requestID == input.requestID }?.let {
            check(it.record.owner == owner && it.record.snapshot.matches(input)) { "expired" }
            if (input.operation == PermissionOperation.CANCEL && (it.record.snapshot.status.pending || it.record.snapshot.permissionGranted)) set(it, PermissionRequestStatus.CANCELLED)
            return it.record.snapshot
        }
        replay.entries.removeAll { !it.value.live() }
        val key = SessionKey(owner.pairingID, owner.session)
        check(replay[key]?.seen?.contains(input.requestID) != true) { "expired" }
        if (input.operation != PermissionOperation.STATUS) {
            if (key !in replay) {
                check(replay.size < PermissionRequestContract.MAX_REPLAY_SESSIONS) { "busy" }
                replay[key] = ReplayFence(sessionActive)
            }
            val fence = replay.getValue(key)
            check(fence.seen.size < PermissionRequestContract.MAX_REQUESTS_PER_SESSION) { "busy" }
            fence.seen += input.requestID
        }
        val remaining = input.expiresAtEpochMilliseconds - wallNow()
        if (remaining <= 0) return PermissionRequestSnapshot(input, PermissionRequestStatus.EXPIRED)
        require(remaining <= PermissionRequestContract.MAX_LIFETIME_MS) { "invalid" }
        if (input.operation == PermissionOperation.STATUS) return PermissionRequestSnapshot(input, PermissionRequestStatus.CANCELLED)
        if (input.operation != PermissionOperation.CANCEL && !supported(input.category)) return PermissionRequestSnapshot(input, PermissionRequestStatus.UNSUPPORTED)
        entries.removeAll {
            val status = it.record.snapshot.status
            (input.operation == PermissionOperation.REQUEST && it.record.owner == owner && it.record.request.category == input.category &&
                (status == PermissionRequestStatus.GRANTED || (status == PermissionRequestStatus.AWAITING_OS &&
                    (it.deadline <= monotonicNow() || it.record.request.expiresAtEpochMilliseconds <= wallNow())))) ||
                (!status.pending && status != PermissionRequestStatus.GRANTED &&
                    (it.deadline <= monotonicNow() || it.record.request.expiresAtEpochMilliseconds <= wallNow()))
        }
        check(entries.size < PermissionRequestContract.MAX_RECORDS &&
            (input.operation == PermissionOperation.CANCEL || entries.none { it.record.owner == owner && it.record.request.category == input.category && it.record.snapshot.status.pending })) { "busy" }
        val record = PermissionRequestRecord(owner = owner, request = input, snapshot = PermissionRequestSnapshot(input,
            if (input.operation == PermissionOperation.CANCEL) PermissionRequestStatus.CANCELLED else PermissionRequestStatus.PENDING))
        entries += Entry(record, monotonicNow() + remaining) { sessionActive() && live() }
        changed()
        return record.snapshot
    }
    @Synchronized fun approve(ticket: String, begin: (PermissionCategory, () -> Boolean) -> Unit) {
        refresh()
        val entry = entries.firstOrNull { it.record.ticket == ticket && it.record.snapshot.status == PermissionRequestStatus.PENDING } ?: return
        set(entry, PermissionRequestStatus.AWAITING_OS)
        continueLocalAttempt(ticket, begin)
    }
    @Synchronized fun continueLocalAttempt(ticket: String, begin: (PermissionCategory, () -> Boolean) -> Unit) {
        refresh()
        val entry = entries.firstOrNull { it.record.ticket == ticket && it.record.snapshot.status == PermissionRequestStatus.AWAITING_OS } ?: return
        if (!mayContinue(ticket)) return
        begin(entry.record.request.category) { mayContinue(ticket) }
        refresh()
    }
    @Synchronized fun deny(ticket: String) = finish(ticket, PermissionRequestStatus.DENIED)
    @Synchronized fun cancel(ticket: String) = finish(ticket, PermissionRequestStatus.CANCELLED)
    @Synchronized fun completeLocalAttempt(ticket: String) {
        refresh()
        entries.firstOrNull { it.record.ticket == ticket && it.record.snapshot.status == PermissionRequestStatus.AWAITING_OS }
            ?.let { set(it, PermissionRequestStatus.DENIED) }
    }
    private fun finish(ticket: String, status: PermissionRequestStatus) {
        refresh()
        entries.firstOrNull { it.record.ticket == ticket && it.record.snapshot.status.pending }?.let { set(it, status) }
    }
    @Synchronized fun mayContinue(ticket: String): Boolean {
        refresh()
        return entries.any { it.record.ticket == ticket && it.record.snapshot.status == PermissionRequestStatus.AWAITING_OS && it.live() }
    }
    @Synchronized fun nextRefreshDelayMillis(): Long? = entries.mapNotNull { entry ->
        val status = entry.record.snapshot.status
        when {
            status == PermissionRequestStatus.GRANTED -> minOf(5_000L,
                entry.deadline - monotonicNow(), entry.record.request.expiresAtEpochMilliseconds - wallNow()).takeIf { it > 0 }
            status == PermissionRequestStatus.AWAITING_OS ->
                if (monotonicNow() - entry.deadline >= PermissionRequestContract.MAX_LIFETIME_MS) 5_000L else 1_000L
            status == PermissionRequestStatus.PENDING -> minOf(5_000L,
                entry.deadline - monotonicNow(), entry.record.request.expiresAtEpochMilliseconds - wallNow()).coerceAtLeast(0)
            else -> null
        }
    }.minOrNull()
    @Synchronized fun refresh() {
        entries.forEach { entry ->
            val status = entry.record.snapshot.status
            if (!status.pending && status != PermissionRequestStatus.GRANTED) return@forEach
            when {
                !entry.live() -> set(entry, PermissionRequestStatus.CANCELLED)
                status == PermissionRequestStatus.PENDING && (monotonicNow() >= entry.deadline || wallNow() >= entry.record.request.expiresAtEpochMilliseconds) ->
                    set(entry, PermissionRequestStatus.EXPIRED)
                status == PermissionRequestStatus.AWAITING_OS && featureAllowed(entry.record.request.category) && granted(entry.record.request.category) ->
                    set(entry, if (entry.live()) PermissionRequestStatus.GRANTED else PermissionRequestStatus.CANCELLED)
                status == PermissionRequestStatus.GRANTED && monotonicNow() < entry.deadline &&
                    wallNow() < entry.record.request.expiresAtEpochMilliseconds &&
                    (!featureAllowed(entry.record.request.category) || !granted(entry.record.request.category)) -> set(entry, PermissionRequestStatus.DENIED)
            }
        }
    }
    private fun set(entry: Entry, status: PermissionRequestStatus) {
        entry.record = entry.record.copy(snapshot = PermissionRequestSnapshot(entry.record.request, status))
        changed()
    }
}
