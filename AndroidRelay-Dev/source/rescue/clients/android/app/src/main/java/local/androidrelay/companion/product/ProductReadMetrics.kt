package local.androidrelay.companion.product

import java.util.concurrent.atomic.AtomicLong
import org.json.JSONObject

internal object ProductReadMetrics {
    val mediaMetadata = AtomicLong()
    val notificationInventory = AtomicLong()
    val statusReads = AtomicLong()
    val passiveStatusReads = AtomicLong()
    val notificationSnapshots = AtomicLong()
    val relayStatusSends = AtomicLong()
    val relayNotificationSends = AtomicLong()
    val relayClipboardSends = AtomicLong()
    val localKeepalives = AtomicLong()
    private var previewLists = 0L
    private var previewRows = 0L
    private var previewThreads = 0L
    private var lastPreview = longArrayOf(0, 0, 0, 0)
    @Synchronized fun threadPreviewsRead(threads: Long, candidates: Long, parts: Long, elapsedMs: Long) {
        previewLists++; previewRows += candidates + parts; previewThreads += threads
        lastPreview = longArrayOf(threads, candidates, parts, elapsedMs.coerceAtLeast(0))
    }
    @Synchronized fun threadPreviewReads(): JSONObject = JSONObject()
        .put("lists", previewLists).put("totalThreads", previewThreads).put("totalExtraRows", previewRows)
        .put("lastThreads", lastPreview[0]).put("lastCandidateRows", lastPreview[1]).put("lastPartRows", lastPreview[2])
        .put("lastExtraRows", lastPreview[1] + lastPreview[2]).put("lastElapsedMs", lastPreview[3])
}
