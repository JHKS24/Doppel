package local.androidrelay.companion.product

import android.view.View
import android.view.ViewGroup

internal class ProductLive<V, T>(
    private val read: () -> T,
    private val kind: (T) -> Any? = { it },
    private val write: (V, T) -> Unit = { _, _ -> },
    private val place: (V, V) -> Unit,
    private val build: (T) -> V,
) {
    private var value = read()
    var view: V = build(value)
        private set

    fun refresh() {
        val next = read()
        if (next == value) return
        val rebuilt = kind(next) != kind(value)
        value = next
        if (rebuilt) {
            val old = view
            view = build(next)
            place(old, view)
        } else write(view, next)
    }

    companion object {
        fun swap(old: View, next: View) {
            val parent = old.parent as? ViewGroup ?: return
            val index = parent.indexOfChild(old)
            val params = old.layoutParams
            parent.removeViewAt(index)
            parent.addView(next, index, params)
        }
    }
}
