package local.androidrelay.companion.bridge

import android.os.ParcelFileDescriptor
import java.io.FileNotFoundException
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

object BridgePipeWriter {
    private val workers = ThreadPoolExecutor(2, 2, 30, TimeUnit.SECONDS,
        ArrayBlockingQueue<Runnable>(32), ThreadPoolExecutor.AbortPolicy()).apply { allowCoreThreadTimeOut(true) }

    fun open(payload: String): ParcelFileDescriptor {
        val pipe = ParcelFileDescriptor.createReliablePipe()
        try {
            workers.execute {
                val output = ParcelFileDescriptor.AutoCloseOutputStream(pipe[1])
                try {
                    output.write(payload.toByteArray(Charsets.UTF_8))
                    output.flush()
                } catch (_: Exception) {
                    try { pipe[1].closeWithError("Read interrupted") } catch (_: Exception) { }
                } finally { try { output.close() } catch (_: Exception) { } }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            pipe.forEach { try { it.close() } catch (_: Exception) { } }
            throw FileNotFoundException("Bridge is busy; retry")
        }
        return pipe[0]
    }
}
