package local.androidrelay.companion.product.clips

import android.graphics.Bitmap
import android.widget.ImageView
import java.util.concurrent.ExecutorService

internal class ClipboardPreviews(
    private val worker: ExecutorService,
    private val main: (() -> Unit) -> Unit,
    private val ask: (String, (ByteArray?) -> Unit) -> Unit,
    private val pixels: Int,
) {
    private val kept = HashMap<String, Bitmap>()
    private val failed = HashSet<String>()
    private var asking: String? = null
    private var turn = 0

    fun picture(id: String) = kept[id]

    fun remember(id: String, bitmap: Bitmap) {
        val scale = minOf(1f, pixels.toFloat() / maxOf(bitmap.width, bitmap.height))
        kept[id] = Bitmap.createScaledBitmap(bitmap, maxOf(1, (bitmap.width * scale).toInt()), maxOf(1, (bitmap.height * scale).toInt()), true)
        failed.remove(id)
        next()
    }

    fun keep(ids: Set<String>) {
        kept.keys.retainAll(ids)
        failed.retainAll(ids)
    }

    fun show(visible: List<Pair<String, ImageView>>) {
        visible.forEach { (id, view) -> kept[id]?.let { if (view.drawable == null) view.setImageBitmap(it) } }
        if (asking != null) return
        val (id, view) = visible.firstOrNull { (id, _) -> id !in kept && id !in failed } ?: return
        asking = id
        val now = turn
        ask(id) { bytes ->
            if (now != turn) return@ask
            worker.execute {
                val picture = bytes?.let { runCatching { PresentClip.picture(it, pixels) }.getOrNull() }
                main {
                    if (now != turn) return@main
                    asking = null
                    if (picture == null) failed += id else {
                        kept[id] = picture
                        view.setImageBitmap(picture)
                    }
                    next()
                }
            }
        }
    }

    var next: () -> Unit = {}

    fun stop() {
        turn++
        asking = null
        failed.clear()
    }
}
