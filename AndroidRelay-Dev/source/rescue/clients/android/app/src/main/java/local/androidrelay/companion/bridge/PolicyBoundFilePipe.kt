package local.androidrelay.companion.bridge

import android.os.ParcelFileDescriptor
import local.androidrelay.companion.product.ProductSignals
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

object PolicyBoundFilePipe {
    private val workers = ThreadPoolExecutor(2, 2, 30, TimeUnit.SECONDS,
        ArrayBlockingQueue<Runnable>(8), ThreadPoolExecutor.AbortPolicy()).apply { allowCoreThreadTimeOut(true) }

    fun open(file: File, allowed: () -> Boolean): ParcelFileDescriptor = open({ file.inputStream() }, allowed)

    fun open(source: () -> java.io.InputStream, allowed: () -> Boolean): ParcelFileDescriptor {
        if (!allowed()) throw FileNotFoundException("Feature unavailable")
        val pipe = ParcelFileDescriptor.createReliablePipe()
        val changed: () -> Unit = {
            if (!allowed()) runCatching { pipe[1].closeWithError("Transfer permission changed") }
            Unit
        }
        ProductSignals.addListener(changed)
        try {
            workers.execute {
                try {
                    ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { output ->
                        source().use { input ->
                            val buffer = ByteArray(32_768)
                            while (true) {
                                check(allowed())
                                val count = input.read(buffer)
                                if (count < 0) break
                                check(allowed())
                                output.write(buffer, 0, count)
                            }
                        }
                    }
                } catch (_: Exception) { runCatching { pipe[1].closeWithError("Transfer interrupted") } }
                finally { ProductSignals.removeListener(changed); runCatching { pipe[1].close() } }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            ProductSignals.removeListener(changed)
            pipe.forEach { runCatching { it.close() } }
            throw FileNotFoundException("Bridge is busy; retry")
        }
        return pipe[0]
    }
}
