package local.androidrelay.companion.relay

import local.androidrelay.companion.RelayIdentity

internal class CompanionInstallCoordinator(
    private val store: Store,
    private val platform: Platform,
    private val authorized: (Receipt) -> Boolean,
) {
    enum class State { PREPARED, BLOCKED_PERMISSION, PENDING_CONSENT, INSTALLING, UNKNOWN, AWAITING_RECONNECT, COMPLETED, REJECTED, REVOKED }
    data class Receipt(
        val pairing: String, val resource: String, val version: Long, val hash: String,
        val bytes: Long, val generation: Long, val nonce: String,
        val session: Int = -1, val submitted: Boolean = false, val state: State = State.PREPARED,
    ) {
        fun sameArtifact(other: Receipt) = pairing == other.pairing && resource == other.resource &&
            version == other.version && hash == other.hash && bytes == other.bytes
        val needsReconciliation: Boolean get() = submitted && state !in setOf(State.COMPLETED, State.REJECTED)
        fun rejectionPolicy(currentPairing: String?): Map<String, Boolean> =
            if (submitted && state == State.REJECTED && pairing == currentPairing)
                mapOf("companionUpdateRejected" to true,
                    "companionUpdateRejected:${RelayIdentity.packageName}:$version:$hash" to true,
                    "companionUpdateRejected:${RelayIdentity.packageName}:$version:$hash:$resource" to true)
            else emptyMap()
    }
    interface Store { fun read(): Receipt?; fun save(receipt: Receipt) }
    interface Platform {
        fun canInstall(): Boolean
        fun prepare(receipt: Receipt): Int
        fun commit(receipt: Receipt, beforeSubmit: () -> Unit)
        fun abandon(session: Int)
        fun hasSession(session: Int): Boolean
    }
    @Synchronized fun begin(target: Receipt): Receipt {
        val old = store.read()
        if (old != null && old.submitted && old.state !in setOf(State.REJECTED, State.COMPLETED) && platform.hasSession(old.session)) return old
        if (old != null && old.sameArtifact(target) && old.state == State.COMPLETED) return old
        check(authorized(target)) { "permission" }
        if (old != null && !old.submitted && old.session >= 0) platform.abandon(old.session)
        store.save(target)
        if (!platform.canInstall()) return persist(target.copy(state = State.BLOCKED_PERMISSION))
        val session = platform.prepare(target)
        val prepared = target.copy(session = session)
        var mayHaveSubmitted = false
        try {
            store.save(prepared)
            platform.commit(prepared) {
                store.save(prepared.copy(submitted = true, state = State.UNKNOWN))
                check(authorized(prepared)) { "permission" }
                mayHaveSubmitted = true
            }
        } catch (error: Exception) {
            if (!mayHaveSubmitted) {
                platform.abandon(session)
                store.save(prepared.copy(session = -1))
            }
            throw error
        }
        val current = store.read() ?: error("unavailable")
        return if (current.state == State.UNKNOWN) persist(current.copy(state = State.INSTALLING)) else current
    }
    @Synchronized fun status(nonce: String, session: Int, state: State): Receipt? {
        val old = store.read() ?: return null
        if (!old.submitted || old.nonce != nonce || old.session != session ||
            old.state in setOf(State.COMPLETED, State.REJECTED)) return old
        require(state in setOf(State.PENDING_CONSENT, State.AWAITING_RECONNECT, State.REJECTED, State.UNKNOWN))
        val permitted = state == State.REJECTED || authorized(old)
        if (state == State.PENDING_CONSENT && (old.state == State.REVOKED || !permitted)) {
            platform.abandon(old.session)
            return persist(old.copy(session = -1, submitted = false, state = State.REVOKED))
        }
        if (old.state == State.REVOKED && state != State.REJECTED) return old
        return persist(old.copy(state = if (permitted) state else State.REVOKED))
    }
    @Synchronized fun reconcile(pairing: String, installedVersion: Long): Receipt? {
        val old = store.read() ?: return null
        if (old.pairing != pairing) return old
        if (old.submitted && installedVersion >= old.version) return persist(old.copy(state = State.COMPLETED))
        if (old.submitted && old.state !in setOf(State.COMPLETED, State.REJECTED) &&
            !platform.hasSession(old.session)) return persist(old.copy(session = -1, submitted = false,
                state = if (old.state == State.REVOKED) State.REVOKED else State.PREPARED))
        return old
    }
    @Synchronized fun revoke(): Receipt? {
        val old = store.read() ?: return null
        if (old.state in setOf(State.REJECTED, State.COMPLETED)) return old
        if (old.state == State.PENDING_CONSENT) {
            platform.abandon(old.session)
            return persist(old.copy(session = -1, submitted = false, state = State.REVOKED))
        }
        if (!old.submitted && old.session >= 0) platform.abandon(old.session)
        return persist(old.copy(state = State.REVOKED))
    }
    private fun persist(receipt: Receipt): Receipt { store.save(receipt); return receipt }
}
