package local.androidrelay.companion.product.send

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.v4.V4PhotoBatches
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.sharing.OutgoingFileStore
import local.androidrelay.companion.sharing.OutgoingOrigin
import local.androidrelay.companion.sharing.OutgoingOwner
import local.androidrelay.companion.sharing.PhotoNumber
import local.androidrelay.companion.sharing.SendEnd
import local.androidrelay.companion.sharing.SendOrder
import local.androidrelay.companion.sharing.SendOrderFiles
import local.androidrelay.companion.sharing.SentPhotoLog
import local.androidrelay.companion.sharing.ShareConfirmedWork
import local.androidrelay.companion.sharing.SharedFileManifest

internal object Sending : SentPhotos {
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "send-line").apply { isDaemon = true } }
    private val readers = Executors.newCachedThreadPool { Thread(it, "relay-share-copy").apply { isDaemon = true } }
    private val main by lazy { Handler(Looper.getMainLooper()) }
    private val watchers = LinkedHashSet<() -> Unit>()
    private val told = AtomicBoolean()
    private var log: SentPhotoLog? = null
    @Volatile private var mac: OutgoingOwner? = null
    @Volatile var line: SendLine? = null
        private set

    fun start(context: Context) {
        val app = context.applicationContext
        val line = line(app)
        SentPhotos.now = this
        ProductSignals.addSharingStateListener(line::wake)
        ProductSignals.addListener(line::reopened)
        ProductSignals.addPairingListener { worker.execute { look(app); line.wake() } }
        worker.execute { look(app); runCatching { log(app).load() } }
        line.restore()
    }

    @Synchronized fun line(context: Context): SendLine = line ?: context.applicationContext.let { app ->
        SendLine(SendOrderFiles(File(app.filesDir, "sharing/orders")), Phone(app), { worker.execute(it) },
            listener = V4PhotoBatches.news, cleanup = { readers.execute(it) })
    }.also { line = it }

    @Synchronized private fun log(context: Context) = log ?: SentPhotoLog(File(context.filesDir, "sharing/sent-photos")).also { log = it }

    private fun look(app: Context) {
        mac = OutgoingFileStore(app).mainOwner()
        changed()
    }

    fun settled(context: Context, origin: OutgoingOrigin, file: SharedFileManifest, end: SendEnd) {
        val app = context.applicationContext
        val photo = origin.photo
        if (end == SendEnd.RECEIVED && photo != null) runCatching {
            (file.requestedMac ?: file.requestedBy ?: OutgoingFileStore(app).mainOwner()?.key)?.let { log(app).add(it, photo, System.currentTimeMillis()) }
        }
        origin.order?.let { line(app).settled(it, origin.index, file.transferID, end) }
        changed()
    }

    fun forget(context: Context, owner: OutgoingOwner) {
        val app = context.applicationContext
        log(app).run { forget(owner.key); forget(owner.pairingID) }
        line(app).run { cancel(orders(owner.pairingID).first) }
        changed()
    }

    fun left(mac: String): Pair<List<String>, Int> = line?.orders(mac) ?: (emptyList<String>() to 0)

    fun changed() {
        if (told.compareAndSet(false, true)) main.post { told.set(false); watchers.toList().forEach { it() } }
    }

    override fun state(photo: PhotoItem): SentPhotos.State {
        val owner = mac
        return when {
            owner == null -> SentPhotos.State.NONE
            line?.carries(owner.pairingID, photo.id) == true -> SentPhotos.State.SENDING
            sentAt(photo) != null -> SentPhotos.State.SENT
            else -> SentPhotos.State.NONE
        }
    }

    override fun sentAt(photo: PhotoItem): Long? {
        val owner = mac ?: return null
        val saved = synchronized(this) { log } ?: return null
        return PhotoNumber(photo.id, photo.modified).let { saved.at(owner.key, it) ?: saved.at(owner.pairingID, it) }
    }

    override fun watch(changed: () -> Unit) { watchers += changed }

    override fun unwatch(changed: () -> Unit) { watchers -= changed }

    private class Phone(private val app: Context) : SendLine.Phone {
        private val store by lazy { OutgoingFileStore(app) }
        private val silent = HashSet<String>()

        override fun target(order: SendOrder): SendLine.Target {
            val gate = if (store.permits(order.feature)) SendLine.Gate.OPEN else SendLine.Gate.CLOSED
            val owner = store.owner(order)
            return when {
                owner != null -> SendLine.Target(owner.pairingID, gate)
                RelayConfigurationStore.isRemoved(app, order.destination) -> SendLine.Target(order.destination, SendLine.Gate.GONE)
                else -> SendLine.Target(order.destination, SendLine.Gate.CLOSED)
            }
        }

        override fun copies() = store.copies()

        override fun room() = store.room()

        override fun stage(order: SendOrder, index: Int, id: String, to: String, cancellation: CancellationSignal, proceed: () -> Unit, room: (Long) -> Unit, progress: (Float) -> Unit) =
            if (!order.given) store.stagePicked(order, index, id, to, proceed, room, progress, cancellation)
            else if (order.id in silent) throw TimeoutException("share_expired")
            else try {
                ShareConfirmedWork.wait(60_000, ::later, readers) { gate ->
                    store.stagePicked(order, index, id, to, { proceed(); gate() }, room, progress, gate.cancellation)
                }
            } catch (error: TimeoutException) { silent += order.id; throw error }

        private fun later(delay: Long, work: () -> Unit): () -> Unit {
            val timer = Runnable { work() }
            main.postDelayed(timer, delay)
            return { main.removeCallbacks(timer) }
        }

        override fun withdraw(id: String) = store.withdraw(id)

        override fun release(held: List<String>) = held.map(Uri::parse).forEach { uri ->
            runCatching { app.contentResolver.releasePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
        }
    }
}
