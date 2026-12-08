package local.androidrelay.companion.notifications

internal class NotificationApprovalState(private val store: Store,
    private val managed: (Boolean) -> Unit = {}, private val hidden: (Boolean) -> Unit) {
    data class Receipt(val managed: Boolean = false, val pair: String? = null, val id: Int? = null,
        val pending: String? = null, val pendingPair: String? = null, val cleanup: Set<Int> = emptySet(),
        val approvals: Map<String, Int> = emptyMap(), val pendingWasManaged: Boolean? = null)
    interface Store { fun read(): Receipt; fun write(receipt: Receipt) }
    private var receipt = Receipt()
    private var loaded = false
    private var failed = false
    private var currentPair: String? = null
    private var verified = false
    private var epoch = 0L
    data class ReadTarget(val epoch: Long, val pair: String, val id: Int)
    @Synchronized fun readTarget(): ReadTarget? {
        load()
        val pair = currentPair ?: return null
        val id = receipt.id ?: return null
        return if (!failed && receipt.managed && receipt.pair == pair && receipt.pending == null && receipt.cleanup.isEmpty())
            ReadTarget(epoch, pair, id) else null
    }
    private fun approvals() = receipt.approvals + if (receipt.pair != null && receipt.id != null)
        mapOf(receipt.pair!! to receipt.id!!) else emptyMap()
    @Synchronized fun observePairing(pair: String?, paired: Set<String>? = null) {
        load()
        if (currentPair != pair) { currentPair = pair; verified = false; epoch++ }
        val saved = approvals()
        val retained = if (paired == null) saved else saved.filterKeys { it in paired }
        val id = retained[pair]
        val next = receipt.copy(pair = pair.takeIf { id != null }, id = id, approvals = retained,
            cleanup = receipt.cleanup + saved.filterKeys { it !in retained }.values)
        if (next != receipt) replace(next)
        publish()
    }
    @Synchronized fun begin(token: String, pair: String) {
        load(); check(!failed && pair == currentPair) { "association_storage" }
        check(receipt.cleanup.size < 32) { "association_cleanup" }
        verified = false
        replace(receipt.copy(managed = true, pending = token, pendingPair = pair,
            pendingWasManaged = receipt.pendingWasManaged ?: receipt.managed))
    }
    @Synchronized fun created(token: String, pair: String, id: Int, accepted: Boolean) {
        load(); require(id >= 0)
        verified = false
        val ownsPending = receipt.pending == token && receipt.pendingPair == pair
        val next = if (accepted && ownsPending && currentPair == pair)
            receipt.copy(managed = true, pair = pair, id = id, pending = null, pendingPair = null,
                approvals = approvals() + (pair to id), pendingWasManaged = null,
                cleanup = receipt.cleanup + listOfNotNull(approvals()[pair]?.takeIf { it != id }))
        else receipt.copy(managed = true, pending = if (ownsPending) null else receipt.pending,
            pendingPair = if (ownsPending) null else receipt.pendingPair, cleanup = receipt.cleanup + id)
        replace(next)
    }
    @Synchronized fun unsuccessful(token: String) {
        load()
        if (receipt.pending == token) replace(receipt.copy(pending = null, pendingPair = null,
            managed = (receipt.pendingWasManaged ?: receipt.managed) || receipt.cleanup.isNotEmpty() || approvals().isNotEmpty(), pendingWasManaged = null))
    }
    @Synchronized fun recoverInterrupted(pair: String?, ownedIDs: Set<Int>, requestInFlight: Boolean) {
        load()
        if (requestInFlight || receipt.pending == null || receipt.pendingPair != pair || currentPair != pair) return
        replace(receipt.copy(managed = true, pending = null, pendingPair = null, pendingWasManaged = null))
        validate(pair, ownedIDs)
    }
    @Synchronized fun cleanupIDs(): Set<Int> { load(); return receipt.cleanup.toSet() }
    @Synchronized fun cleaned(id: Int) { load(); replace(receipt.copy(cleanup = receipt.cleanup - id)) }
    @Synchronized fun validate(pair: String?, ownedIDs: Set<Int>) {
        load()
        if (failed) { store.write(receipt); failed = false }
        verified = pair == currentPair && receipt.pair == pair && pair != null &&
            receipt.id in ownedIDs && receipt.pending == null && receipt.cleanup.isEmpty()
        publish()
    }
    @Synchronized fun needsValidation(): Boolean { load(); return receipt.managed }
    @Synchronized fun granted() = loaded && !failed && receipt.managed && verified
    @Synchronized fun storageFailed() = failed
    @Synchronized fun failure() { failed = true; verified = false; epoch++; publish() }
    private fun load() {
        if (loaded) return
        loaded = true
        try { receipt = store.read() } catch (error: Exception) { loaded = false; failure(); throw error }
        publish()
    }
    private fun replace(next: Receipt) {
        verified = false; epoch++; hidden(true)
        try { store.write(next); receipt = next; failed = false }
        catch (error: Exception) { failed = true; publish(); throw error }
        publish()
    }
    private fun publish() {
        managed(receipt.managed || failed)
        hidden(failed || (receipt.managed && !verified))
    }
}
