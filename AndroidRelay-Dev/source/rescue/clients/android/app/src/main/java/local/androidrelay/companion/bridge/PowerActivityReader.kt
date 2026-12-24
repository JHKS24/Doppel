package local.androidrelay.companion.bridge

import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

internal class PowerActivityReader(
    private val now: () -> Long = SystemClock::uptimeMillis,
    private val sample: (ScheduledExecutorService) -> PowerActivityProto.Activity? = ::samplePower,
) {
    private var cached: PowerActivityProto.Activity? = null
    private var sampledAt = Long.MIN_VALUE
    private var epoch: Long? = null
    @Synchronized fun read(deadlines: ScheduledExecutorService, mediaEpoch: Long): JSONObject {
        val time = now()
        if (epoch != mediaEpoch || sampledAt == Long.MIN_VALUE || time < sampledAt || time - sampledAt >= 5_000) {
            epoch = mediaEpoch; sampledAt = time
            cached = runCatching { sample(deadlines) }.getOrNull()
        }
        return cached?.let { JSONObject().put("lastActivityMilliseconds", it.lastActivityMilliseconds).put("awake", it.awake) }
            ?: JSONObject().put("unsupported", true)
    }
    companion object {
        private fun samplePower(deadlines: ScheduledExecutorService): PowerActivityProto.Activity? {
            val power = Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java)
                .invoke(null, "power") as IBinder
            val pipe = ParcelFileDescriptor.createPipe()
            val timeout = deadlines.schedule({ runCatching { pipe[0].close() } }, 2, TimeUnit.SECONDS)
            try {
                power.dumpAsync(pipe[1].fileDescriptor, arrayOf("--proto"))
                pipe[1].close()
                return ParcelFileDescriptor.AutoCloseInputStream(pipe[0]).use { input ->
                    val bytes = ByteArrayOutputStream()
                    val buffer = ByteArray(4096)
                    while (true) {
                        val size = input.read(buffer)
                        if (size < 0) break
                        check(bytes.size() + size <= 256 * 1024)
                        bytes.write(buffer, 0, size)
                    }
                    PowerActivityProto.parse(bytes.toByteArray())
                }
            } finally {
                timeout.cancel(false)
                runCatching { pipe[0].close() }; runCatching { pipe[1].close() }
            }
        }
    }
}
