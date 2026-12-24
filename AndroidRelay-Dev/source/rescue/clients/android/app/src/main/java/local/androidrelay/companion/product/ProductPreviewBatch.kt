package local.androidrelay.companion.product

import android.content.Context
import android.os.CancellationSignal
import local.androidrelay.companion.relay.RelayRefusal
import local.androidrelay.companion.relay.RelayRefusalReason
import local.androidrelay.companion.sharing.RecentShareCatalog
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Callable
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.Future

internal class PreviewWorkPool(workers: Int = 3, capacity: Int = 24) {
    private val executor = ThreadPoolExecutor(workers, workers, 0, TimeUnit.MILLISECONDS,
        ArrayBlockingQueue<Runnable>(capacity), { task -> Thread(task, "relay-preview").apply { isDaemon = true } },
        ThreadPoolExecutor.AbortPolicy())
    fun <T> submit(work: () -> T): Future<T> = try { executor.submit(Callable(work)) }
        catch (_: RejectedExecutionException) { throw RelayRefusal(RelayRefusalReason.PREVIEW_POOL) }
    fun cancel(job: Future<*>, cancelProvider: () -> Unit) {
        try { cancelProvider() } finally { job.cancel(true); executor.remove(job as Runnable) }
    }
}

object ProductPreviewBatch {
    private val photoWorkers = PreviewWorkPool(workers = 2, capacity = 24)
    private val iconWorkers = PreviewWorkPool(workers = 1, capacity = 12)
    fun read(context: Context, parameters: JSONObject, photos: Boolean): JSONObject {
        val workers = if (photos) photoWorkers else iconWorkers
        if (photos) check(ProductPermissions.hasPhotoAccess(context)) { "permission" }
        val encoded = parameters.getString("ids")
        require(encoded.length <= 50_000) { "size" }
        val array = JSONArray(encoded)
        require(array.length() in 1..12) { "size" }
        val ids = (0 until array.length()).map { array.getString(it) }.distinct()
        val jobs = mutableListOf<Pair<Future<JSONObject>, CancellationSignal>>()
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(6)
        try {
            for (id in ids) {
                val signal = CancellationSignal()
                val job = workers.submit {
                    signal.throwIfCanceled()
                    try {
                        if (photos) RecentShareCatalog.thumbnail(context, JSONObject().put("id", id), signal)
                        else {
                            val value = ProductDevice.icon(context, id, parameters.optBoolean("revisionOnly"))
                            JSONObject().put("id", id).put("iconRevision", value.getString("iconRevision")).apply {
                                if (value.has("png")) put("mime", "image/png").put("data", value.getString("png"))
                            }
                        }
                    } catch (error: Exception) {
                        JSONObject().put("id", id).put("error", if (error is SecurityException || error.message == "permission") "permission" else "unavailable")
                    }
                }
                jobs.add(job to signal)
            }
            val entries = JSONArray()
            for ((index, pair) in jobs.withIndex()) {
                entries.put(try { pair.first.get(maxOf(1L, deadline - System.nanoTime()), TimeUnit.NANOSECONDS) }
                    catch (_: java.util.concurrent.TimeoutException) {
                        workers.cancel(pair.first) { pair.second.cancel() }
                        JSONObject().put("id", ids[index]).put("error", "timeout")
                    })
            }
            return JSONObject().put("entries", entries)
        }
        finally { for ((job, signal) in jobs) if (!job.isDone) workers.cancel(job) { signal.cancel() } }
    }
}
