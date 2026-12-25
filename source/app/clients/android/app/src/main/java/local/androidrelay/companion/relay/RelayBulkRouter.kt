package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*

object RelayBulkRouter {
    interface Handler {
        fun primaryChanged() {}
        fun forget(pairingID: String) {}
        fun cleanupUpdate(pairingID: String, transferID: String) { error("unsupported_operation") }
        fun control(pairingID: String, session: Any, route: String, message: V2Wire, send: (V2Wire) -> Boolean)
        fun record(pairingID: String, transferID: String, offset: ULong, bytes: ByteArray)
        fun paused(pairingID: String, transferID: String)
        fun pausedBinding(pairingID: String, transferID: String, session: Any, route: String) = paused(pairingID, transferID)
        fun recordBound(pairingID: String, transferID: String, session: Any, route: String, offset: ULong, bytes: ByteArray) = record(pairingID, transferID, offset, bytes)
        fun controlWithBytes(pairingID: String, session: Any, route: String, message: V2Wire,
                             bytes: (ByteArray) -> Boolean, send: (V2Wire) -> Boolean) = control(pairingID, session, route, message, send)
    }
    @Volatile private var handler: Handler? = null
    val available get() = handler != null
    internal fun primaryChanged() {
        RelayExecution.inbound.execute { handler?.primaryChanged() }
    }
    internal fun forget(pairingID: String) { handler?.forget(pairingID) }
    internal fun cleanupUpdate(pairingID: String, transferID: String) =
        checkNotNull(handler) { "unavailable" }.cleanupUpdate(pairingID, transferID)
    private data class Binding(val session: Any, val pairing: String, val route: String)
    private val bindings = mutableMapOf<Pair<String, String>, Binding>()
    @Synchronized fun install(value: Handler) { check(handler == null); handler = value }
    @Synchronized fun bind(transferID: String, pairingID: String, session: Any, route: String, resume: Boolean = false) {
        val key = pairingID to transferID
        val old = bindings[key]
        require(old == null || old.pairing == pairingID) { "permission" }
        bindings[key] = Binding(session, pairingID, (session as? RelayPhoneSession)?.owner ?: route)
    }
    @Synchronized fun unbind(pairingID: String, transferID: String) { bindings.remove(pairingID to transferID) }
    internal fun receive(session: RelayPhoneSession, route: String, record: V2OpenedRecord,
                         bytes: (ByteArray) -> Boolean = { false }, send: (V2Wire) -> Boolean) {
        check("bulkV2" in session.channel.negotiatedCapabilities) { "capability_required" }
        val store = handler ?: error("capability_required")
        if (record.kind == V2RecordKind.TRANSFER_CONTROL) {
            if ((record.message as? V2TransferOffer)?.purpose == V2TransferPurpose.COMPANIONUPDATE)
                check("helperGatewayV2" in session.channel.negotiatedCapabilities) { "capability_required" }
            store.controlWithBytes(session.pairingID, session, route, checkNotNull(record.message), bytes, send)
        } else {
            val (header, bytes) = V2BulkHeader.decodeRecord(record.plaintext)
            require(synchronized(this) { bindings[session.pairingID to header.transferID] == Binding(session, session.pairingID, session.owner) }) { "invalid" }
            store.recordBound(session.pairingID, header.transferID, session, route, header.offset, bytes)
        }
    }
    @Synchronized internal fun route(session: RelayPhoneSession, transferID: String): String =
        bindings[session.pairingID to transferID]?.takeIf { it.session === session }?.route ?: error("not_found")
    internal fun retire(session: RelayPhoneSession) {
        val owned = synchronized(this) {
            val owned = bindings.filterValues { it.session === session }
            bindings.entries.removeAll { it.value.session === session }; owned
        }
        owned.forEach { (id, binding) -> handler?.pausedBinding(binding.pairing, id.second, binding.session, binding.route) }
    }
}
