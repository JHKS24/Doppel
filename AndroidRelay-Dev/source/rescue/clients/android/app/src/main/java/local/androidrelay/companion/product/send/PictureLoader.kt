package local.androidrelay.companion.product.send

import android.graphics.Bitmap
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.util.LruCache
import android.widget.ImageView
import java.util.concurrent.Executors
import java.util.concurrent.Future

internal class PictureLoader<K : Any>(private val large: ((K) -> Bitmap)? = null, private val read: (K, CancellationSignal) -> Bitmap) {
    private class Load(val key: Any, val signal: CancellationSignal) { var task: Future<*>? = null }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newFixedThreadPool(READERS)
    private val loads = HashMap<ImageView, Load>()
    private val kept = object : LruCache<K, Bitmap>((Runtime.getRuntime().maxMemory() / 8).coerceAtMost(LIMIT).toInt()) {
        override fun sizeOf(key: K, value: Bitmap) = value.allocationByteCount
    }

    fun show(view: ImageView, key: K) {
        val current = loads[view]
        if (current?.key == key) return
        stop(view)
        val ready = kept.get(key)
        if (ready != null) {
            view.setImageBitmap(ready)
            return
        }
        view.setImageDrawable(null)
        val load = Load(key, CancellationSignal())
        loads[view] = load
        load.task = worker.submit {
            val picture = runCatching { read(key, load.signal) }.getOrNull()
            main.post {
                if (picture != null) kept.put(key, picture)
                if (loads[view] !== load) return@post
                loads.remove(view)
                if (picture != null) view.setImageBitmap(picture)
            }
        }
    }

    fun kept(key: K): Bitmap? = kept.get(key)

    fun large(key: K, done: (Bitmap) -> Unit) {
        val open = large ?: return
        if (worker.isShutdown) return
        worker.execute {
            val picture = runCatching { open(key) }.getOrNull() ?: return@execute
            picture.prepareToDraw()
            main.post { done(picture) }
        }
    }

    fun stop(view: ImageView) {
        val load = loads.remove(view) ?: return
        load.signal.cancel()
        load.task?.cancel(false)
    }

    fun close() {
        loads.keys.toList().forEach(::stop)
        worker.shutdownNow()
        kept.evictAll()
    }

    private companion object {
        const val READERS = 3
        const val LIMIT = 48L * 1024 * 1024
    }
}
