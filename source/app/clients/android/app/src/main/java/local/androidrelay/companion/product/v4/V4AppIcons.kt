package local.androidrelay.companion.product.v4

import android.app.Activity
import android.graphics.Rect
import android.view.View
import android.view.ViewTreeObserver
import android.widget.ImageView
import local.androidrelay.companion.product.AppFiles
import local.androidrelay.companion.product.DoppLook
import local.androidrelay.companion.product.DoppPhoneApp
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.send.PictureLoader

internal class V4AppIcons(private val activity: Activity, private val ui: ProductComponents, page: View) {
    private val pictures = PictureLoader<Pair<String, String>> { (pkg, id), _ ->
        AppFiles.read { DoppLook.bitmap(checkNotNull(DoppLook.icon(activity, pkg, id)), ui.theme.dp(ProductComponents.APP_ICON)) }
    }
    private val waiting = LinkedHashMap<ImageView, Pair<String, String>>()
    private val area = Rect()
    private val shown = ViewTreeObserver.OnPreDrawListener {
        waiting.entries.removeIf { (view, app) -> view.getGlobalVisibleRect(area).also { if (it) pictures.show(view, app) } }
        true
    }

    init {
        page.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) { view.viewTreeObserver.addOnPreDrawListener(shown) }
            override fun onViewDetachedFromWindow(view: View) {
                view.viewTreeObserver.removeOnPreDrawListener(shown)
                pictures.close()
            }
        })
    }

    fun clear() = waiting.clear()

    fun view(app: DoppPhoneApp): View = ui.appIcon(app.name, DoppLook.hasIcon(activity, app.pkg)).also {
        if (it is ImageView) waiting[it] = app.pkg to app.id
    }
}
