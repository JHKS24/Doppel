package local.androidrelay.companion.product.v4

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong
import local.androidrelay.companion.product.TransferFailure
import local.androidrelay.companion.product.send.SendLine
import local.androidrelay.companion.product.send.SendProgress
import local.androidrelay.companion.product.send.Sending
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.sharing.SendOrder
import local.androidrelay.companion.sharing.ShareFileRequest

internal object V4PhotoBatches {
    class Finished(val order: String, val summary: V4PhotoSend.Summary<Uri>, val feature: String = PHOTOS) {
        val photos get() = feature == PHOTOS
    }
    class NoMac : IllegalStateException("no_mac")

    const val PHOTOS = SendLine.PHOTOS
    private val main by lazy { Handler(Looper.getMainLooper()) }
    private val waiting = ArrayDeque<Finished>()
    private val cancelled = HashSet<String>()
    private val tellers = HashMap<String, (Finished) -> Unit>()
    private val last = AtomicLong()
    private var listener: ((Finished) -> Boolean)? = null

    val news = object : SendLine.Listener {
        override fun ready(news: SendLine.Ready) {
            main.post {
                val failed = news.failed.map(Uri::parse)
                val queued = (news.order.items - news.failed.toSet()).map(Uri::parse).toSet()
                hand(Finished(news.order.id, V4PhotoSend.Summary(news.sent, failed, news.error, queued, news.waiting), news.order.feature))
            }
        }

        override fun done(order: SendOrder, received: Int, failed: Int, error: Throwable?) {
            main.post { V4Deliveries.done(order.feature == PHOTOS, received, failed, error) }
        }

        override fun changed() = Sending.changed()
    }

    fun listen(show: (Finished) -> Boolean) {
        listener = show
        while (waiting.isNotEmpty() && show(waiting.first())) waiting.removeFirst()
    }

    fun stopListening(show: (Finished) -> Boolean) { if (listener === show) listener = null }

    fun watch(changed: () -> Unit) { Sending.watch(changed); changed() }

    fun unwatch(changed: () -> Unit) = Sending.unwatch(changed)

    fun progress(mac: String?): SendProgress? = Sending.line?.progress(mac)

    fun send(app: Context, uris: List<Uri>, feature: String = PHOTOS, requestedBy: String? = null): String? {
        val mac = requestedBy ?: RelayConfigurationStore.primaryPairingID(app)
        val id = UUID.randomUUID().toString()
        val error = when {
            mac == null -> NoMac()
            queue(app, id, uris, feature, mac, null) -> return id
            else -> TransferFailure("space")
        }
        main.post { hand(Finished(id, V4PhotoSend.Summary(emptyList(), uris, error), feature)) }
        return null
    }

    fun share(app: Context, request: ShareFileRequest, tell: (Finished) -> Unit): String? {
        val id = UUID.randomUUID().toString()
        if (queue(app, id, request.uris, request.feature, request.mac, request)) return id.also { tellers[id] = tell }
        tell(Finished(id, V4PhotoSend.Summary(emptyList(), request.uris, TransferFailure("space")), request.feature))
        return null
    }

    fun unread(order: String) = (Sending.line?.left(order) ?: 0) > 0

    private fun queue(app: Context, id: String, uris: List<Uri>, feature: String, mac: String, request: ShareFileRequest?): Boolean {
        val line = Sending.line(app)
        val documents = uris.filter { it.scheme == "content" && it.authority != MediaStore.AUTHORITY && !DocumentsContract.isTreeUri(it) }
        val saved = if (documents.isEmpty()) emptySet() else app.contentResolver.persistedUriPermissions.filter { it.isReadPermission }.map { it.uri }.toSet()
        val shared = if (documents.isEmpty()) emptySet() else line.heldBy(documents.map { it.toString() })
        val held = documents.filter { uri -> uri.toString() in shared || uri !in saved && runCatching {
            app.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }.isSuccess }
        return line.add(SendOrder(id, feature, mac, RelayConfigurationStore.loadPairing(app, mac, enabledOnly = false)?.macID,
            uris.map { it.toString() }, held.map { it.toString() }, last.updateAndGet { maxOf(it + 1, System.currentTimeMillis()) },
            request != null, request?.declaredType))
    }

    fun restore(app: Context) = Sending.start(app)

    fun cancelAll(mac: String?) = stop(Sending.line?.orders(mac)?.first.orEmpty(), V4Deliveries::cancelled)

    fun stop(orders: List<String>, finished: (SendLine.Stopped) -> Unit = {}) {
        if (orders.isEmpty()) return
        cancelled += orders
        waiting.removeAll { it.order in orders }
        tellers -= orders.toSet()
        Sending.line?.cancel(orders) { result -> main.post { finished(result) } }
    }

    private fun hand(done: Finished) {
        if (done.order in cancelled) return
        val tell = tellers.remove(done.order)
        if (tell != null) tell(done) else if (listener?.invoke(done) != true) waiting.addLast(done)
    }
}
