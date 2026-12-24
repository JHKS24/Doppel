package local.androidrelay.companion.product

import android.app.Activity
import android.os.Build
import android.view.WindowInsetsController

internal class ProductBars(private val activity: Activity) {
    private val holders = HashSet<Any>()
    private var kept: Int? = null

    fun hold(who: Any) {
        if (!holders.add(who) || holders.size > 1 || Build.VERSION.SDK_INT < 30) return
        val control = activity.window.insetsController ?: return
        kept = control.systemBarsAppearance and BOTH
        control.setSystemBarsAppearance(0, BOTH)
    }

    fun free(who: Any) {
        if (!holders.remove(who) || holders.isNotEmpty() || Build.VERSION.SDK_INT < 30) return
        kept?.let { activity.window.insetsController?.setSystemBarsAppearance(it, BOTH) }
        kept = null
    }

    private companion object {
        const val BOTH = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
    }
}
