package local.androidrelay.companion.relay

import local.androidrelay.companion.RelayIdentity

internal class CompanionInstallCoordinator(
    private val store: Store,
    private val platform: Platform,
    private val finished: (Receipt) -> Unit = {},
    private val authorized: (Receipt) -> Boolean,
) {
    enum class State {
        PREPARED, BLOCKED_PERMISSION, PENDING_CONSENT, INSTALLING, UNKNOWN, AWAITING_RECONNECT,
        COMPLETED, REJECTED, REVOKED, FAILED, NO_SPACE;
        val failed get() = this == FAILED || this == NO_SPACE
        val terminal get() = failed || this == COMPLETED || this == REJECTED
    }
    data class Receipt(
        val pairing: String, val resource: String, val version: Long, val hash: String,
        val bytes: Long, val generation: Long, val nonce: String,
        val session: Int = -1, val submitted: Boolean = false, val state: State = State.PREPARED,
    ) {
        fun sameArtifact(other: Receipt) = pairing == other.pairing && resource == other.resource &&
            version == other.version && hash == other.hash && bytes == other.bytes
        val needsReconciliation: Boolean get() = submitted && !state.terminal
        fun completedBy(installedVersion: Long) = !state.terminal && installedVersion >= version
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
        fun discardConsent(receipt: Receipt)
    }
    private fun noSpace(error: Throwable): Boolean =
        generateSequence(error) { it.cause }.any { it.message?.contains("ENOSPC") == true || it.message?.contains("not enough space", true) == true }
    fun begin(target: Receipt): Receipt {
        synchronized(store) {
            val old = store.read()
            if (old != null && old.needsReconciliation && platform.hasSession(old.session)) return old
            if (old != null && old.sameArtifact(target) && old.state == State.COMPLETED) return old
            check(authorized(target)) { "permission" }
            if (old != null && old.needsReconciliation) platform.discardConsent(old)
            if (old != null && !old.submitted && old.session >= 0) abandonIfPresent(old.session)
            store.save(target)
            if (!platform.canInstall()) return persist(target.copy(state = State.BLOCKED_PERMISSION))
        }
        val session = try { platform.prepare(target) } catch (error: Exception) {
            synchronized(store) { if (store.read() == target) persist(target.copy(state = if (noSpace(error)) State.NO_SPACE else State.FAILED)) }
            throw error
        }
        return synchronized(store) {
            val prepared = target.copy(session = session)
            var mayHaveSubmitted = false
            try {
                check(store.read() == target) { "permission" }
                store.save(prepared)
                platform.commit(prepared) {
                    store.save(prepared.copy(submitted = true, state = State.UNKNOWN))
                    check(authorized(prepared)) { "permission" }
                    mayHaveSubmitted = true
                }
            } catch (error: Exception) {
                if (!mayHaveSubmitted) {
                    platform.abandon(session)
                    val current = store.read()
                    if (current?.nonce == target.nonce && current.session == session) store.save(target)
                }
                throw error
            }
            val current = store.read() ?: error("unavailable")
            if (current.state == State.UNKNOWN) persist(current.copy(state = State.INSTALLING)) else current
        }
    }
    fun status(nonce: String, session: Int, state: State): Receipt? = synchronized(store) {
        val old = store.read() ?: return null
        if (!old.submitted || old.nonce != nonce || old.session != session ||
            old.state.terminal) return old
        if (state.failed || state == State.REJECTED) return persist(old.copy(state = state))
        require(state in setOf(State.PENDING_CONSENT, State.AWAITING_RECONNECT, State.UNKNOWN))
        val permitted = authorized(old)
        if (state == State.PENDING_CONSENT && (old.state == State.REVOKED || !permitted)) {
            abandonIfPresent(old.session)
            return persist(old.copy(session = -1, submitted = false, state = State.REVOKED))
        }
        if (old.state == State.REVOKED) return old
        return persist(old.copy(state = if (permitted) state else State.REVOKED))
    }
    fun reconcile(pairing: String?, installedVersion: Long): Receipt? = synchronized(store) {
        val old = store.read() ?: return null
        if (old.completedBy(installedVersion)) {
            if (!old.submitted && old.session >= 0) abandonIfPresent(old.session)
            if (old.state == State.PENDING_CONSENT) {
                abandonIfPresent(old.session)
                platform.discardConsent(old)
            }
            return persist(old.copy(state = State.COMPLETED))
        }
        if (!old.needsReconciliation || pairing == null || platform.hasSession(old.session)) return old
        platform.discardConsent(old)
        persist(old.copy(session = -1, submitted = false,
            state = if (old.state == State.REVOKED || old.pairing != pairing) State.REVOKED else State.PREPARED))
    }
    fun revoke(): Receipt? = synchronized(store) {
        val old = store.read() ?: return null
        if (old.state.terminal) return old
        if (old.state == State.PENDING_CONSENT) {
            abandonIfPresent(old.session)
            return persist(old.copy(session = -1, submitted = false, state = State.REVOKED))
        }
        if (!old.submitted && old.session >= 0) abandonIfPresent(old.session)
        return persist(old.copy(session = if (old.submitted) old.session else -1, state = State.REVOKED))
    }
    private fun abandonIfPresent(session: Int) {
        if (platform.hasSession(session)) platform.abandon(session)
    }
    private fun persist(receipt: Receipt): Receipt {
        store.save(receipt)
        if (receipt.state.terminal) finished(receipt)
        return receipt
    }
}
