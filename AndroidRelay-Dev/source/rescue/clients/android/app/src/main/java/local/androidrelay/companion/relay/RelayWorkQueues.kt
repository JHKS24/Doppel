package local.androidrelay.companion.relay

import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.RejectedExecutionException

internal class RelayWorkQueues(private val onFailure: (Throwable) -> Unit = {}) {
    private val product = worker("relay-requests-events", 4)
    private val status = worker("relay-status")
    private val screen = worker("relay-screen-start")
    private val audio = worker("relay-audio-start")
    private val cover = worker("relay-cover")
    private val quality = worker("relay-screen-quality")
    private val control = worker("relay-input-control")
    private val interactive = worker("relay-interactive", 4)
    private val snapshots = worker("relay-snapshots")
    private val events = worker("relay-call-events")
    private val files = worker("relay-bulk")
    private val mutations = RelayTargetQueues(RelayExecution.inbound)

    fun control(block: () -> Unit): Boolean = submit(control, block)
    fun product(block: () -> Unit): Boolean = submit(product, block)
    fun gateway(block: () -> Unit): Boolean = screen(block)
    fun screen(block: () -> Unit): Boolean = submit(screen, block)
    fun audio(block: () -> Unit): Boolean = submit(audio, block)
    fun cover(block: () -> Unit): Boolean = submit(cover, block)
    fun quality(block: () -> Unit): Boolean = submit(quality, block)
    fun interactive(block: () -> Unit): Boolean = submit(interactive, block)
    fun snapshot(block: () -> Unit): Boolean = submit(snapshots, block)
    fun event(block: () -> Unit): Boolean = submit(events, block)
    fun request(action: String, block: () -> Unit): Boolean = when (action) {
        "status" -> submit(status, block)
        "relayPing", "relaySync", "contentSyncSettings", NativeLANPromotion.ACTION -> control(block)
        in INTERACTIVE -> interactive(block)
        in FILE_ACTIONS -> submit(files, block)
        else -> product(block)
    }
    fun request(request: local.androidrelay.companion.protocolv2.V2ProductRequest, block: () -> Unit): Boolean =
        requestAsync(request) { done -> try { block() } finally { done() } }
    fun requestAsync(request: local.androidrelay.companion.protocolv2.V2ProductRequest,
        block: (() -> Unit) -> Unit): Boolean {
        if (request.action !in RelayRequestDispatcher.MUTATIONS) return request(request.action) { block {} }
        return mutations.submit(mutationTarget(request), block)
    }
    private fun mutationTarget(request: local.androidrelay.companion.protocolv2.V2ProductRequest): String = when {
        request.action.startsWith("call") -> "calls"
        request.action.startsWith("notification") -> "notifications/${request.parameters["id"] ?: "collection"}"
        request.action.startsWith("clipboard") -> "clipboard"
        request.action.startsWith("findPhone") -> "findPhone"
        request.action in setOf("sendSMS", "sendMMS") -> "messages/${request.parameters["number"] ?: request.parameters["address"] ?: request.parameters["threadID"] ?: "send"}"
        request.action in setOf("finish", "ackFile") -> "file/${request.parameters["id"] ?: request.parameters["transferID"]}"
        else -> request.action
    }
    fun close() {
        mutations.close()
        listOf(control, screen, audio, cover, quality, status, product, interactive, snapshots, events, files).forEach { it.shutdownNow() }
    }

    private fun submit(worker: ThreadPoolExecutor, block: () -> Unit): Boolean = try {
        worker.execute { runCatching(block).onFailure(onFailure) }; true
    } catch (_: RejectedExecutionException) { false }

    private fun worker(name: String, threads: Int = 1) = ThreadPoolExecutor(threads, threads, 0L,
        TimeUnit.MILLISECONDS, LinkedBlockingQueue(), { task ->
            Thread(task, name).apply { isDaemon = true }
        }, ThreadPoolExecutor.AbortPolicy())

    companion object {
        val INTERACTIVE = setOf("callState", "callAnswer", "callReject", "callEnd", "callDial", "sendSMS", "smsReceipt", "mmsReceipt",
            "notification", "notificationAction", "notificationClearAll", "mediaCommand", "clipboardSet", "clipboardAck",
            "clipboardImageAck", "clipboardImageCancel", "findPhone", "findPhoneStop", "setDnd", "relayActionReceipt", "phoneControlState", "phoneControl", "latencyProbeStart")
        val FILE_ACTIONS = setOf("prepareRecent", "phoneMediaOpen", "phoneMediaRead", "phoneMediaClose", "folderAccess", "createFolder", "offerInFolder", "offer", "put", "finish", "get", "ackFile", "transferStatus", "cancel",
            "mmsAttachmentPrepare", "mmsAttachmentRead", "mmsAttachmentDiscard", "mmsOffer", "mmsPut", "mmsFinish", "sendMMS",
            "clipboardImageRead", "clipboardImageBegin", "clipboardImagePut", "clipboardImageFinish")
    }
}
