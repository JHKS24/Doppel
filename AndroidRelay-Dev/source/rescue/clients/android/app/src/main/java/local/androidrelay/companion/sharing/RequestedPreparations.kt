package local.androidrelay.companion.sharing

import android.os.CancellationSignal
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Future
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import local.androidrelay.companion.product.TransferFailure
import org.json.JSONObject

internal data class RequestedSource(val kind: String, val uri: String, val token: String, val stamp: String? = null) {
    fun json(): JSONObject = JSONObject().put("kind", kind).put("uri", uri).put("token", token).put("stamp", stamp)
    fun same(other: RequestedSource) = kind == other.kind && uri == other.uri

    companion object {
        fun parse(value: String): RequestedSource? = value.takeIf { it.isNotEmpty() }?.let {
            val body = JSONObject(it)
            RequestedSource(body.getString("kind"), body.getString("uri"), body.getString("token"),
                body.optString("stamp").takeIf(String::isNotEmpty))
        }
    }
}

internal class RequestedPreparations(
    private val execute: (() -> Unit) -> Unit,
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
    private val answerWithin: Long = ANSWER_MILLIS,
    val later: (Long, () -> Unit) -> Future<*>? = { _, _ -> null },
) {
    sealed interface State {
        data class Preparing(val done: Long, val size: Long) : State
        data class Ready(val file: SharedFileManifest) : State
    }
    class Job internal constructor(internal val source: RequestedSource) {
        internal val settled = CountDownLatch(1)
        @Volatile internal var outcome: Result<SharedFileManifest>? = null
        @Volatile internal var done = 0L
        @Volatile internal var size = 0L
        val cancellation = CancellationSignal()
        fun advance(bytes: Long) { proceed(); done = bytes }
        fun proceed() { if (cancellation.isCanceled) throw TransferFailure("cancelled") }
        internal fun settle(result: Result<SharedFileManifest>) { outcome = result; settled.countDown() }
    }
    private val jobs = LinkedHashMap<String, Job>()
    private val used = HashMap<String, Long>()
    private val expirations = HashMap<String, Future<*>>()

    @Synchronized fun expire(id: String, delay: Long, block: () -> Unit) {
        val task = later(delay) { forgetExpiry(id); block() } ?: return
        expirations.put(id, task)?.cancel(false)
    }
    @Synchronized fun forgetExpiry(id: String) { expirations.remove(id)?.cancel(false) }

    @Synchronized fun touch(id: String) {
        val time = now()
        used.values.removeAll { time - it >= IN_USE_MILLIS }
        used[id] = time
    }
    @Synchronized fun inUse(id: String) = used[id]?.let { now() - it < IN_USE_MILLIS } == true

    fun follow(id: String, source: RequestedSource, size: () -> Long, finished: () -> SharedFileManifest?,
        prepare: (Job) -> SharedFileManifest): State {
        var started = false
        val job = synchronized(this) {
            touch(id)
            jobs.entries.removeAll { (other, value) -> value.outcome != null && !inUse(other) }
            jobs[id] ?: run {
                finished()?.let { return State.Ready(it) }
                Job(source).also { jobs[id] = it; started = true }
            }
        }
        require(job.source.same(source)) { "invalid" }
        if (started) {
            execute { job.settle(runCatching { job.proceed(); job.size = size(); prepare(job) }) }
            job.settled.await(answerWithin, TimeUnit.MILLISECONDS)
        }
        val outcome = job.outcome ?: return State.Preparing(job.done, job.size)
        synchronized(this) { if (jobs[id] === job) jobs.remove(id) }
        return State.Ready(outcome.getOrThrow())
    }
    fun cancel(id: String) {
        val job = synchronized(this) { used.remove(id); jobs[id] }
        job?.cancellation?.cancel()
    }

    companion object {
        const val ANSWER_MILLIS = 300L
        const val IN_USE_MILLIS = 30_000L
        private val workers = ScheduledThreadPoolExecutor(2) { Thread(it, "requested-files").apply { isDaemon = true } }
            .apply { removeOnCancelPolicy = true }
        val shared = RequestedPreparations({ workers.execute(it) },
            later = { delay, block -> workers.schedule({ runCatching(block) }, delay, TimeUnit.MILLISECONDS) })
    }
}
