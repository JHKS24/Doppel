package local.androidrelay.companion.product

import local.androidrelay.companion.sharing.PhotosMimePolicy
import android.content.Context
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.relay.RelayBulkRouter
import local.androidrelay.companion.sharing.OutgoingFileStore
import local.androidrelay.companion.sharing.SharedFileManifest
import java.io.File
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

class BulkTransferService(
    private val root: File,
    private val allowed: (V2TransferOffer, Boolean) -> Boolean,
    private val source: (String) -> SharedFileManifest,
    private val read: (String, Long, Int) -> ByteArray,
    private val publish: (V2TransferOffer, File) -> Unit,
    private val retireSource: (String) -> Unit,
    private val publishScoped: ((String, V2TransferOffer, File) -> Unit)? = null,
    private val companionPairingAllowed: (String) -> Boolean = { true },
    private val companionUpdateChanged: () -> Unit = {},
    private val outgoingPairingAllowed: (String) -> Boolean = { true },
    private val companionRouteAllowed: (Any, String) -> Boolean = { _, _ -> true },
    private val withOutgoingAuthority: (String, () -> Unit) -> Boolean = { _, action -> action(); true },
    private val cancelSource: (String) -> Unit = retireSource,
    private val readWindow: (String, ((Long, Int) -> ByteArray) -> List<ByteArray>) -> List<ByteArray> =
        { id, consume -> consume { offset, length -> read(id, offset, length) } },
    private val checkDestination: (FileManifest) -> Boolean = { true },
) : RelayBulkRouter.Handler {
    private fun failure(error: Exception) =
        if (error.isStorageFull()) V2ErrorCode.SPACE else V2RefusalNames.shared(error.message)

    private val stores = mutableMapOf<String, BulkTransferStore>()
    @Synchronized fun companionUpdateStatus(pairingID: String): V2TransferStatus? =
        stores[pairingID]?.companionUpdateStatus()
    private fun permitted(pairingID: String, offer: V2TransferOffer, outgoing: Boolean): Boolean =
        allowed(offer, outgoing) && ((!outgoing && offer.folderToken == null) || outgoingPairingAllowed(pairingID)) &&
            (offer.purpose != V2TransferPurpose.COMPANIONUPDATE || companionPairingAllowed(pairingID))
    private fun permitted(pairingID: String, offer: V2TransferOffer, outgoing: Boolean, session: Any, route: String): Boolean =
        permitted(pairingID, offer, outgoing) && (offer.purpose != V2TransferPurpose.COMPANIONUPDATE || companionRouteAllowed(session, route))
    private fun <T> outgoingAuthority(pairing: String, outgoing: Boolean, action: () -> T): T {
        if (!outgoing) return action()
        var result: Result<T>? = null
        if (!withOutgoingAuthority(pairing) {
            result = runCatching {
                if (!outgoingPairingAllowed(pairing)) throw TransferFailure("permission")
                action()
            }
        }) throw TransferFailure("permission")
        return checkNotNull(result).getOrThrow()
    }
    @Synchronized override fun primaryChanged() {
        stores.filterKeys { !outgoingPairingAllowed(it) }.forEach { (pairing, store) ->
            store.outgoingIDs().forEach { id -> retire(pairing, id); store.releaseOutgoing(id) }
        }
    }
    @Synchronized override fun forget(pairingID: String) {
        routes.values.filter { it.pairing == pairingID }.forEach { retire(pairingID, it.id) }
        stores.remove(pairingID)?.close()
    }
    private fun updateChanged(store: BulkTransferStore, id: String) {
        if (store.manifest(id).purpose == V2TransferPurpose.COMPANIONUPDATE) companionUpdateChanged()
    }
    @Synchronized override fun cleanupUpdate(pairingID: String, transferID: String) {
        store(pairingID).cleanupUpdate(transferID)
        retire(pairingID, transferID)
    }
    private data class Route(val pairing: String, val id: String, val session: Any, val path: String, val control: (V2Wire) -> Boolean, val bytes: (ByteArray) -> Boolean)
    private val routes = mutableMapOf<String, Route>()
    private val flushes = mutableMapOf<String, java.util.concurrent.ScheduledFuture<*>>()
    private val deadlines = mutableMapOf<String, java.util.concurrent.ScheduledFuture<*>>()
    private val timer = ScheduledThreadPoolExecutor(1) { Thread(it, "bulk-durable-ack").apply { isDaemon = true } }.apply { removeOnCancelPolicy = true }
    private fun armDeadline(id: String) {
        deadlines.remove(id)?.cancel(false)
        val route = routes[id] ?: return
        lateinit var deadline: java.util.concurrent.ScheduledFuture<*>
        deadline = timer.schedule({ synchronized(this) {
            if (deadlines[id] !== deadline) return@synchronized
            deadlines.remove(id)
            if (routes[id] === route) runCatching {
                if (store(route.pairing).status(route.id).state != V2TransferState.COMMITTING)
                    paused(route.pairing, route.id)
            }
        } }, 10, TimeUnit.SECONDS)
        deadlines[id] = deadline
    }
    private fun store(pairing: String): BulkTransferStore {
        SafeTransferStore.validID(pairing)
        return stores.getOrPut(pairing) { BulkTransferStore(File(root, pairing)) }
    }
    override fun control(pairingID: String, session: Any, route: String, message: V2Wire, send: (V2Wire) -> Boolean) =
        controlWithBytes(pairingID, session, route, message, { false }, send)
    override fun controlWithBytes(pairingID: String, session: Any, route: String, message: V2Wire,
                                  bytes: (ByteArray) -> Boolean, send: (V2Wire) -> Boolean) {
        val id = message.toMap()["transferID"] as? String ?: return
        val selected = synchronized(this) { stores[pairingID] }
        val state = selected?.let { runCatching { it.status(id) }.getOrNull() }
        val publication = message is V2TransferCommit || (state?.state == V2TransferState.COMMITTING &&
            (message is V2TransferStatusRequest || message is V2TransferResume))
        if (!publication || selected == null) { controlSerialized(pairingID, session, route, message, bytes, send); return }
        try {
            fun authorize(offer: V2TransferOffer) {
                if (!permitted(pairingID, offer, selected.isOutgoing(id), session, route)) throw TransferFailure("permission")
                if (offer.purpose == V2TransferPurpose.COMPANIONUPDATE && session is local.androidrelay.companion.relay.RelayPhoneSession &&
                    "helperGatewayV2" !in session.channel.negotiatedCapabilities) throw TransferFailure("capability_required")
            }
            authorize(selected.manifest(id))
            val key = pairingID + "/" + id
            val publicationRoute = synchronized(this) {
                val current = selected.status(id)
                val admitted = current.state == V2TransferState.COMMITTING || current.state == V2TransferState.COMPLETED ||
                    (message is V2TransferCommit && current.bindingID == message.bindingID &&
                        current.durableOffset == current.size && !BulkTransferStore.terminal(current.state))
                if (admitted) {
                    deadlines.remove(key)?.cancel(false); flushes.remove(key)?.cancel(false)
                    routes[key]
                } else null
            }
            val publish: (V2TransferOffer, File) -> Unit = { offer, body ->
                authorize(offer)
                if (selected.isOutgoing(id)) outgoingAuthority(pairingID, true) { retireSource(id) }
                else if (offer.purpose == V2TransferPurpose.COMPANIONUPDATE)
                    (publishScoped ?: throw TransferFailure("unsupported_operation"))(pairingID, offer, body)
                else {
                    publish(offer.copy(transferID = bulkPublicationID(pairingID, id)), body)
                }
            }
            val result = try {
                if(message is V2TransferCommit) selected.commit(id, message.bindingID, publish) else selected.reconcile(id, publish)
            } finally {
                synchronized(this) {
                    if (publicationRoute != null && routes[key] === publicationRoute) {
                        val current = selected.status(id)
                        if (current.bindingID == null) retire(pairingID, id)
                        else if (current.state != V2TransferState.COMMITTING) armDeadline(key)
                    }
                }
            }
            synchronized(this) {
                updateChanged(selected, id)
                if (BulkTransferStore.terminal(result.state)) retire(pairingID, id)
            }
            check(send(result)) { "unavailable" }
        } catch(error: Exception) {
            val code = if (error !is TransferFailure && error.isStorageFull() &&
                selected.status(id).state == V2TransferState.COMMITTING) V2ErrorCode.UNAVAILABLE else failure(error)
            send(V2Failure(requestID = id, code = code))
        }
    }
    @Synchronized private fun controlSerialized(pairingID: String, session: Any, route: String, message: V2Wire,
                                                bytes: (ByteArray) -> Boolean, send: (V2Wire) -> Boolean) {
        val id = message.toMap()["transferID"] as? String ?: return
        val key = pairingID + "/" + id
        try {
            primaryChanged()
            val store = store(pairingID)
            val transport = (session as? local.androidrelay.companion.relay.RelayPhoneSession)?.channel?.route
                ?: when { route.endsWith("/native") -> V2Transport.NATIVE; route.endsWith("/relay") -> V2Transport.RELAY; else -> V2Transport.LOCAL }
            fun authorized() {
                if (!outgoingPairingAllowed(pairingID) && runCatching { store.manifest(id) }.isFailure) throw TransferFailure("permission")
                val manifest = store.manifest(id)
                if (message is V2TransferCancel && !store.isOutgoing(id)) return
                if (manifest.purpose == V2TransferPurpose.COMPANIONUPDATE && session is local.androidrelay.companion.relay.RelayPhoneSession
                    && "helperGatewayV2" !in session.channel.negotiatedCapabilities) throw TransferFailure("capability_required")
                if (!permitted(pairingID, manifest, store.isOutgoing(id), session, route)) throw TransferFailure("permission")
            }
            fun publication(offer: V2TransferOffer, body: File) {
                authorized()
                if (store.isOutgoing(id)) outgoingAuthority(pairingID, true) { retireSource(id) }
                else if (offer.purpose == V2TransferPurpose.COMPANIONUPDATE) {
                    (publishScoped ?: throw TransferFailure("unsupported_operation"))(pairingID, offer, body)
                }
                else {
                    publish(offer.copy(transferID = bulkPublicationID(pairingID, id)), body)
                }
            }
            fun bind(size: Long, hash: String, selected: V2Transport, resume: Boolean): V2TransferStatus {
                require(selected == transport) { "invalid" }
                authorized()
                RelayBulkRouter.bind(id, pairingID, session, route, resume)
                val status = try { store.bind(id, size, hash, restart = (message as? V2TransferResume)?.restart == true) } catch (error: Exception) { RelayBulkRouter.unbind(pairingID, id); throw error }
                routes[key] = Route(pairingID, id, session, route, send, bytes)
                if (status.durableOffset == status.size && store.isOutgoing(id)) deadlines.remove(key)?.cancel(false)
                else armDeadline(key)
                return status
            }
            val status = when (message) {
                is V2TransferOffer -> {
                    if (message.purpose == V2TransferPurpose.COMPANIONUPDATE && message.size !in 1..(256 * 1024 * 1024)) throw TransferFailure("size")
                    if (!permitted(pairingID, message, false, session, route)) throw TransferFailure("permission")
                    val offered = store.offer(message) {
                        message.purpose != V2TransferPurpose.FILE || checkDestination(message.fileManifest())
                    }
                    if (BulkTransferStore.terminal(offered.state)) offered
                    else bind(message.size, message.sha256, message.transport, false)
                }
                is V2TransferStatusRequest -> {
                    try { store.status(id) } catch (error: TransferFailure) {
                        if (error.reason != "not_found") throw error
                        if (stores.any { (owner, existing) -> owner != pairingID && runCatching { existing.isOutgoing(id) }.getOrDefault(false) }) throw TransferFailure("permission")
                        if (!outgoingPairingAllowed(pairingID)) throw TransferFailure("permission")
                        val m = source(id)
                        val offer = V2TransferOffer(transferID = id, purpose = V2TransferPurpose.FILE, size = m.byteCount,
                            sha256 = m.sha256, chunkBytes = 32768, windowBytes = 262144, transport = transport, name = m.name, mime = m.mimeType)
                        if (!permitted(pairingID, offer, true, session, route)) throw TransferFailure("permission")
                        store.offer(offer, outgoing = true)
                    }
                    authorized(); store.status(id)
                }
                is V2TransferResume -> {
                    authorized()
                    val current = store.status(id)
                    if (current.state == V2TransferState.COMPLETED) current
                    else bind(message.size, message.sha256, message.transport, true)
                }
                is V2TransferAck -> {
                    authorized()
                    val previous = store.status(id)
                    store.acknowledge(message)
                    if (message.durableOffset == previous.size) {
                        deadlines.remove(key)?.cancel(false)
                        return
                    }
                    if (message.durableOffset > previous.durableOffset) armDeadline(key)
                    pump(pairingID, store, id)
                    return
                }
                is V2TransferCommit -> { authorized(); outgoingAuthority(pairingID, store.isOutgoing(id)) { store.commit(id, message.bindingID, ::publication) } }
                is V2TransferCancel -> {
                    authorized()
                    val outgoing = store.isOutgoing(id)
                    outgoingAuthority(pairingID, outgoing) {
                        val result = store.cancel(id)
                        if (outgoing && result.state == V2TransferState.CANCELLED) cancelSource(id)
                        result
                    }
                }
                else -> throw TransferFailure("invalid")
            }
            updateChanged(store, id)
            if (BulkTransferStore.terminal(status.state)) retire(pairingID, id)
            check(send(status)) { "unavailable" }
            if (status.state == V2TransferState.RECEIVING && store.isOutgoing(id)) pump(pairingID, store, id)
        } catch (error: Exception) {
            send(V2Failure(requestID = id, code = failure(error)))
        }
    }
    @Synchronized override fun recordBound(pairingID: String, transferID: String, session: Any, route: String, offset: ULong, bytes: ByteArray) {
        val current = routes[pairingID + "/" + transferID] ?: return
        if (current.session !== session || current.pairing != pairingID) return
        record(pairingID, transferID, offset, bytes, carrier = route)
    }
    @Synchronized override fun pausedBinding(pairingID: String, transferID: String, session: Any, route: String) {
        val current = routes[pairingID + "/" + transferID] ?: return
        if (current.session === session && current.pairing == pairingID) paused(pairingID, transferID)
    }
    @Synchronized override fun record(pairingID: String, transferID: String, offset: ULong, bytes: ByteArray) =
        record(pairingID, transferID, offset, bytes, carrier = null)
    @Synchronized private fun record(pairingID: String, transferID: String, offset: ULong, bytes: ByteArray, carrier: String?) {
        val route = routes[pairingID + "/" + transferID]?.takeIf { it.pairing == pairingID } ?: throw TransferFailure("not_found")
        val path = carrier ?: route.path
        val store = store(pairingID)
        val key = pairingID + "/" + transferID
        try {
            if (!permitted(pairingID, store.manifest(transferID), false, route.session, path)) throw TransferFailure("permission")
            require(offset <= Long.MAX_VALUE.toULong())
            val previous = store.status(transferID).durableOffset
            val ack = store.receive(transferID, offset.toLong(), bytes)
            if (ack != null && ack.durableOffset > previous) updateChanged(store, transferID)
            if (ack != null && ack.durableOffset > previous) armDeadline(key)
            if (ack != null) { flushes.remove(key)?.cancel(false); check(route.control(ack)) }
            else if (!flushes.containsKey(key)) {
                lateinit var flush: java.util.concurrent.ScheduledFuture<*>
                flush = timer.schedule({
                    synchronized(this) {
                        if (flushes[key] !== flush) return@synchronized
                        flushes.remove(key)
                        if (routes[pairingID + "/" + transferID] !== route) return@synchronized
                        try {
                            if (!permitted(pairingID, store.manifest(transferID), false)) throw TransferFailure("permission")
                            store.flush(transferID)?.let {
                                if (it.durableOffset > previous) { armDeadline(key); updateChanged(store, transferID) }
                                check(route.control(it))
                            }
                        }
                        catch (error: Exception) {
                            if (error.isStorageFull()) {
                                runCatching { store.fail(transferID) }
                                route.control(V2Failure(requestID = transferID, code = V2ErrorCode.SPACE))
                            }
                            paused(pairingID, transferID)
                        }
                    }
                }, 100, TimeUnit.MILLISECONDS)
                flushes[key] = flush
            }
        } catch (error: Exception) {
            if (error.isStorageFull()) runCatching { store.fail(transferID) }
            route.control(V2Failure(requestID = transferID,
                code = failure(error)))
            paused(pairingID, transferID)
        }
    }
    private fun pump(pairingID: String, store: BulkTransferStore, id: String) {
        val route = routes[pairingID + "/" + id] ?: throw TransferFailure("not_found")
        if (!permitted(pairingID, store.manifest(id), true, route.session, route.path)) {
            primaryChanged(); throw TransferFailure("permission")
        }
        outgoingAuthority(pairingID, true) {
            readWindow(id) { reader -> store.sourceWindow(id, reader) }.forEach {
                if (!route.bytes(it)) { paused(route.pairing, route.id); throw TransferFailure("unavailable") }
            }
        }
    }
    @Synchronized override fun paused(pairingID: String, transferID: String) {
        val current = store(pairingID)
        try { current.pause(transferID); updateChanged(current, transferID) }
        finally { retire(pairingID, transferID) }
    }
    private fun retire(pairingID: String, id: String) {
        val key = pairingID + "/" + id
        routes.remove(key); deadlines.remove(key)?.cancel(false); flushes.remove(key)?.cancel(false); RelayBulkRouter.unbind(pairingID, id)
    }
    companion object {
        private fun V2TransferOffer.fileManifest() = FileManifest(transferID, name ?: transferID,
            size, sha256, mime ?: "application/octet-stream", folderToken)

        @Synchronized fun install(context: Context, pairingID: String) {
            if (RelayBulkRouter.available) return
            val app = context.applicationContext
            val outbox = OutgoingFileStore(app)
            val downloads = DownloadPublisher(app)
            val signals = android.os.Handler(android.os.Looper.getMainLooper())
            val service = BulkTransferService(File(app.filesDir, "bulk-transfers.v2"),
                { offer, outgoing -> if (offer.purpose == V2TransferPurpose.COMPANIONUPDATE)
                    !outgoing && ProductSettings(app).companionUpdateDeliveryAllowed
                    else offer.purpose == V2TransferPurpose.FILE && ProductSettings(app).let {
                    it.allows("files") || (outgoing && it.allows("photos") && offer.mime?.let(PhotosMimePolicy::supports) == true)
                } }, outbox::manifest, outbox::read,
                { offer, file -> downloads.publish(offer.fileManifest(), file) }, outbox::acknowledge,
                { pairing, offer, file -> local.androidrelay.companion.relay.GatewayUpdates.stage(app, pairing, offer, file) },
                companionPairingAllowed = { owner -> local.androidrelay.companion.relay.RelayConfigurationStore.load(app)?.pairingID == owner },
                companionUpdateChanged = { signals.post { ProductSignals.changed() }; Unit },
                outgoingPairingAllowed = { owner -> local.androidrelay.companion.relay.RelayConfigurationStore.primaryPairingID(app) == owner },
                withOutgoingAuthority = { owner, action -> local.androidrelay.companion.relay.RelayConfigurationStore.withCurrentPairing(app, owner, action) },
                cancelSource = outbox::cancel,
                checkDestination = downloads::checkFolder,
                readWindow = { id, consume -> outbox.readWindow(id, consume) },
                companionRouteAllowed = { session, route ->
                    val owner = session as? local.androidrelay.companion.relay.RelayPhoneSession
                    owner != null && local.androidrelay.companion.relay.RelayPhoneSessions.isCurrent(owner) &&
                        ProductSettings(app).companionUpdateTransferAllowed(owner.paths?.contentReadCost(route, owner) ?: ContentReadCost.UNKNOWN)
                })
            File(app.filesDir, "bulk-transfers.v2").listFiles().orEmpty().filter { it.isDirectory }.forEach { service.store(it.name) }
            service.store(pairingID)
            service.stores.values.forEach { it.releaseWithdrawn(outbox::withdrawn) }
            CompanionUpdateTransferStatus.bind(service::companionUpdateStatus)
            ProductRuntime.store(app).sweep()
            outbox.sweepRequested()
            local.androidrelay.companion.sharing.IncomingStaging(File(app.filesDir, "sharing/incoming")).sweep()
            RelayBulkRouter.install(service)
        }
    }
}
