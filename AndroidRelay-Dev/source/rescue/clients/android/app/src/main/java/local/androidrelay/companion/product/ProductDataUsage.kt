package local.androidrelay.companion.product

import android.annotation.SuppressLint
import android.app.usage.NetworkStats
import android.app.usage.NetworkStatsManager
import android.content.Context
import android.net.ConnectivityManager
import android.os.Process
import android.os.SystemClock
import org.json.JSONObject
import java.util.Calendar
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal object ProductDataUsage {
    private data class Sample(val day: Long, val measuredAt: Long, val bytes: Long?)
    private var sample: Sample? = null
    private var pending = false
    private var nextQuery = 0L
    private val worker = ThreadPoolExecutor(0, 1, 30, TimeUnit.SECONDS, ArrayBlockingQueue<Runnable>(1),
        { task -> Thread(task, "relay-data-usage").apply { isDaemon = true } })

    @Synchronized fun read(context: Context): JSONObject? {
        val current = current(context) ?: return null
        return current.bytes?.let { JSONObject().put("bytes", it)
            .put("dayStartMilliseconds", current.day).put("measuredAtMilliseconds", current.measuredAt) }
    }

    @Synchronized fun today(context: Context): DataUsageReading {
        val current = current(context) ?: return DataUsageReading.Checking
        return current.bytes?.let { DataUsageReading.Measured(it) } ?: DataUsageReading.Unavailable
    }

    private fun current(context: Context): Sample? {
        val day = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0)
        }.timeInMillis
        if (!pending && (SystemClock.elapsedRealtime() >= nextQuery || sample?.day != day)) {
            pending = true
            nextQuery = SystemClock.elapsedRealtime() + 60_000
            val app = context.applicationContext
            worker.execute {
                val now = System.currentTimeMillis()
                val bytes = query(app, day, now)
                synchronized(this) { sample = Sample(day, now, bytes); pending = false }
                ProductDevice.dataUsageCompleted(bytes?.let { JSONObject().put("bytes",it)
                    .put("dayStartMilliseconds",day).put("measuredAtMilliseconds",now) })
            }
        }
        return sample?.takeIf { it.day == day }
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun query(context: Context, from: Long, to: Long): Long? = try {
        val stats = context.getSystemService(NetworkStatsManager::class.java)
            .queryDetailsForUid(ConnectivityManager.TYPE_MOBILE, null, from, to, Process.myUid())
        try {
            val bucket = NetworkStats.Bucket()
            var bytes = 0L
            while (stats.hasNextBucket()) {
                if (!stats.getNextBucket(bucket)) break
                check(bucket.rxBytes >= 0 && bucket.txBytes >= 0)
                bytes = Math.addExact(bytes, Math.addExact(bucket.rxBytes, bucket.txBytes))
            }
            bytes
        } finally { stats.close() }
    } catch (_: Exception) { null }
}
