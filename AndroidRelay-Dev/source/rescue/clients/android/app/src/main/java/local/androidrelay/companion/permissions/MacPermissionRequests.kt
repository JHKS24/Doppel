package local.androidrelay.companion.permissions

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.util.UUID

object MacPermissionRequests {
    private val main = Handler(Looper.getMainLooper())
    private val listeners = linkedSetOf<(PermissionRequestRecord?) -> Unit>()
    private var owner: PermissionRequestOwner? = null
    private var send: ((PermissionRequestInput, Long, (PermissionRequestSnapshot?) -> Unit) -> Unit)? = null
    private var live: () -> Boolean = { false }
    private var generation = Any()
    private var deadline = 0L
    private var clock: PermissionRequestClock? = null
    private var record: PermissionRequestRecord? = null
    var supported: Boolean = false
        private set
    internal fun negotiated(owner: PermissionRequestOwner, supported: Boolean, live: () -> Boolean,
                            send: (PermissionRequestInput, Long, (PermissionRequestSnapshot?) -> Unit) -> Unit) {
        retire()
        this.owner = owner; this.supported = supported; this.live = live; this.send = send
        publish()
    }
    internal fun retire() {
        generation = Any(); owner = null; send = null; live = { false }; supported = false; clock = null
        record?.let { if (it.snapshot.status.pending || it.snapshot.permissionGranted)
            record = it.copy(snapshot = PermissionRequestSnapshot(it.request, PermissionRequestStatus.CANCELLED)) }
        publish()
    }
    fun addListener(listener: (PermissionRequestRecord?) -> Unit) = onMain { listeners += listener; listener(record) }
    fun removeListener(listener: (PermissionRequestRecord?) -> Unit) = onMain { listeners -= listener }
    fun request(category: PermissionCategory) = onMain {
        require(!category.phone)
        cancel()
        clock = null
        val input = PermissionRequestInput(UUID.randomUUID().toString(), category, System.currentTimeMillis() + PermissionRequestContract.MAX_LIFETIME_MS)
        val peer = owner ?: PermissionRequestOwner("", "", "", "")
        record = PermissionRequestRecord(owner = peer, request = input, snapshot = PermissionRequestSnapshot(input,
            if (supported && live()) PermissionRequestStatus.PENDING else PermissionRequestStatus.UNSUPPORTED))
        val started = SystemClock.elapsedRealtime()
        deadline = started + PermissionRequestContract.MAX_LIFETIME_MS
        publish()
        if (!record!!.snapshot.status.pending) return@onMain
        val ticket = record!!.ticket; val epoch = generation; val probe = input.clockProbe()
        send?.invoke(probe, 0) { result -> onMain response@{
            val current = record
            if (epoch !== generation || current?.ticket != ticket || current.snapshot.status != PermissionRequestStatus.PENDING) return@response
            if (!live()) { finish(current, PermissionRequestStatus.CANCELLED); return@response }
            val basis = try {
                PermissionRequestClock(probe, checkNotNull(result), started, SystemClock.elapsedRealtime())
            } catch (_: Exception) {
                finish(current, if (result != null && result.clockEpochMilliseconds == null) PermissionRequestStatus.UNSUPPORTED else PermissionRequestStatus.CANCELLED)
                return@response
            }
            val request = input.copy(expiresAtEpochMilliseconds = basis.requestDeadline)
            clock = basis; deadline = basis.localDeadline
            record = current.copy(request = request, snapshot = PermissionRequestSnapshot(request, PermissionRequestStatus.PENDING))
            publish()
            exchange(PermissionOperation.REQUEST, ticket, epoch)
        } }
    }
    fun cancel() = onMain {
        val old = record ?: return@onMain
        if (!old.snapshot.status.pending) return@onMain
        record = old.copy(snapshot = PermissionRequestSnapshot(old.request, PermissionRequestStatus.CANCELLED))
        publish()
        val basis = clock; val now = SystemClock.elapsedRealtime()
        if (live() && basis != null)
            send?.invoke(old.request.copy(operation = PermissionOperation.CANCEL), basis.commandDeadline(now, PermissionOperation.CANCEL)) { }
    }
    private fun exchange(operation: PermissionOperation, ticket: String, epoch: Any) {
        val old = record?.takeIf { it.ticket == ticket && (it.snapshot.status.pending || it.snapshot.permissionGranted) } ?: return
        if (epoch !== generation) return
        if (!live()) { finish(old, PermissionRequestStatus.CANCELLED); return }
        val now = SystemClock.elapsedRealtime()
        if (old.snapshot.permissionGranted && now >= deadline) return
        if (operation != PermissionOperation.STATUS && old.snapshot.status == PermissionRequestStatus.PENDING && now >= deadline) {
            finish(old, PermissionRequestStatus.EXPIRED); return
        }
        val basis = clock ?: return
        send?.invoke(old.request.copy(operation = operation), basis.commandDeadline(now, operation)) { result -> onMain {
            val current = record
            if (epoch !== generation || current?.ticket != ticket || (!current.snapshot.status.pending && !current.snapshot.permissionGranted)) return@onMain
            when {
                !live() -> finish(current, PermissionRequestStatus.CANCELLED)
                result == null && current.snapshot.status == PermissionRequestStatus.PENDING && SystemClock.elapsedRealtime() >= deadline ->
                    finish(current, PermissionRequestStatus.EXPIRED)
                result == null && operation == PermissionOperation.STATUS -> Unit
                result == null || !result.matches(old.request) -> finish(current, PermissionRequestStatus.CANCELLED)
                result.status == PermissionRequestStatus.PENDING && SystemClock.elapsedRealtime() >= deadline ->
                    finish(current, PermissionRequestStatus.EXPIRED)
                else -> { record = current.copy(snapshot = result); publish() }
            }
            val snapshot = record?.snapshot ?: return@onMain
            if (snapshot.status.pending || snapshot.permissionGranted) {
                val delay = if (SystemClock.elapsedRealtime() - deadline >= PermissionRequestContract.MAX_LIFETIME_MS) 5_000L else 750L
                main.postDelayed({ exchange(PermissionOperation.STATUS, ticket, epoch) }, delay)
            }
        } }
    }
    private fun finish(old: PermissionRequestRecord, status: PermissionRequestStatus) {
        record = old.copy(snapshot = PermissionRequestSnapshot(old.request, status)); publish()
    }
    private fun publish() { listeners.toList().forEach { it(record) } }
    private fun onMain(action: () -> Unit) { if (Looper.myLooper() == Looper.getMainLooper()) action() else main.post(action) }
}
