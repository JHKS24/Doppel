package local.androidrelay.companion.relay

internal class CompanionConsentContinuation<Action>(
    private val store: CompanionInstallCoordinator.Store,
    private val coordinator: CompanionInstallCoordinator,
    private val actions: Actions<Action>,
    private val authorized: (CompanionInstallCoordinator.Receipt) -> Boolean,
) {
    interface Actions<Action> {
        fun preserve(receipt: CompanionInstallCoordinator.Receipt, action: Action)
        fun exists(receipt: CompanionInstallCoordinator.Receipt): Boolean
        fun launch(receipt: CompanionInstallCoordinator.Receipt)
        fun discard(receipt: CompanionInstallCoordinator.Receipt)
    }
    fun hasSavedAction(receipt: CompanionInstallCoordinator.Receipt): Boolean = actions.exists(receipt)
    fun pending(nonce: String, session: Int, action: Action): CompanionInstallCoordinator.Receipt? {
        val old = store.read() ?: return null
        if ((!active(old) && !(old.submitted && old.state == CompanionInstallCoordinator.State.REVOKED)) ||
            old.nonce != nonce || old.session != session) return old
        if (!authorized(old) || old.state == CompanionInstallCoordinator.State.REVOKED) {
            val revoked = coordinator.status(nonce, session, CompanionInstallCoordinator.State.PENDING_CONSENT)
            actions.discard(old)
            return revoked
        }
        if (old.state == CompanionInstallCoordinator.State.PENDING_CONSENT && actions.exists(old)) return old
        actions.preserve(old, action)
        return coordinator.status(nonce, session, CompanionInstallCoordinator.State.PENDING_CONSENT)
    }
    fun recover(): CompanionInstallCoordinator.Receipt? {
        val old = store.read() ?: return null
        if (!active(old)) {
            if (old.submitted && old.state in setOf(CompanionInstallCoordinator.State.COMPLETED,
                    CompanionInstallCoordinator.State.REJECTED, CompanionInstallCoordinator.State.REVOKED)) actions.discard(old)
            return old
        }
        if (!authorized(old) || !actions.exists(old)) return old
        if (old.state == CompanionInstallCoordinator.State.PENDING_CONSENT) return old
        return coordinator.status(old.nonce, old.session, CompanionInstallCoordinator.State.PENDING_CONSENT)
    }
    fun continueSaved() {
        val old = recover() ?: error("unavailable")
        check(authorized(old)) { "permission" }
        check(old.state == CompanionInstallCoordinator.State.PENDING_CONSENT && actions.exists(old)) { "unavailable" }
        actions.launch(old)
    }
    fun revoke(): CompanionInstallCoordinator.Receipt? {
        val old = store.read() ?: return null
        val revoked = coordinator.revoke()
        actions.discard(old)
        return revoked
    }
    private fun active(receipt: CompanionInstallCoordinator.Receipt) = receipt.submitted &&
        receipt.state in setOf(CompanionInstallCoordinator.State.UNKNOWN, CompanionInstallCoordinator.State.INSTALLING,
            CompanionInstallCoordinator.State.PENDING_CONSENT)
}
