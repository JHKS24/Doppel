package local.androidrelay.companion.product

import java.util.concurrent.ExecutionException
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

internal object BoundedMainCall {
    fun <T> run(timeoutMillis: Long, post: (Runnable) -> Unit, work: () -> T): T {
        val task = FutureTask(work)
        post(task)
        return try {
            task.get(timeoutMillis, TimeUnit.MILLISECONDS)
        } catch (error: TimeoutException) {
            task.cancel(false)
            throw IllegalStateException("unavailable", error)
        } catch (error: InterruptedException) {
            task.cancel(false)
            Thread.currentThread().interrupt()
            throw IllegalStateException("unavailable", error)
        } catch (error: ExecutionException) {
            throw error.cause ?: error
        }
    }
}
