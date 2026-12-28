package local.androidrelay.companion.clipboard

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

internal class ClipboardWriteSignal(private val waitMilliseconds: Long = 1_000) {
    private val waiting = AtomicReference<CountDownLatch?>()
    fun changed() { waiting.get()?.countDown() }
    fun <T : Any> readBack(write: () -> Unit, read: () -> T?): T? {
        val latch = CountDownLatch(1)
        waiting.set(latch)
        try {
            write()
            read()?.let { return it }
            check(latch.await(waitMilliseconds, TimeUnit.MILLISECONDS)) { "clipboard_write_failed" }
            return null
        } finally { waiting.compareAndSet(latch, null) }
    }
}
