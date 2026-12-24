package local.androidrelay.companion.product

import java.util.concurrent.atomic.AtomicInteger

internal object AppFiles {
    private const val RELEASE_EVERY = 8
    private val opened = AtomicInteger()

    fun <T> read(open: () -> T): T = open().also {
        if (opened.incrementAndGet() % RELEASE_EVERY == 0) Runtime.getRuntime().gc()
    }
}
