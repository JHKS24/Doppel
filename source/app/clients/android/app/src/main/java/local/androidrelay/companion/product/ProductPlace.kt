package local.androidrelay.companion.product

import android.view.View
import android.view.ViewTreeObserver
import android.widget.ScrollView

internal const val PLACE_END = -1

internal fun View.beforeDrawing(ready: () -> Boolean) {
    viewTreeObserver.addOnPreDrawListener(object : ViewTreeObserver.OnPreDrawListener {
        override fun onPreDraw(): Boolean {
            val done = ready()
            if (done) viewTreeObserver.removeOnPreDrawListener(this)
            return done
        }
    })
}

internal val ScrollView.place get() = if (canScrollVertically(1)) scrollY else PLACE_END

internal fun ScrollView.startAt(place: Int, then: () -> Unit = {}) = beforeDrawing {
    scrollTo(0, if (place == PLACE_END) getChildAt(0).height else place)
    then()
    true
}
