package local.androidrelay.companion.product.v4

import android.app.Activity
import android.content.Intent
import android.view.View
import local.androidrelay.companion.guard.GuardSettingsActivity
import local.androidrelay.companion.product.HomeAlert
import local.androidrelay.companion.product.ProductAccess
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductConnectGuideActivity
import local.androidrelay.companion.product.ProductLive
import local.androidrelay.companion.product.ProductPermissionRequestActivity
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.UiShellCallbacks

internal class V4PageHost(
    val activity: Activity,
    val settings: ProductSettings,
    val ui: ProductComponents,
    val callbacks: UiShellCallbacks,
    refreshers: MutableList<() -> Unit>,
    val open: (String) -> Unit,
    val openConnection: () -> Unit,
    val face: () -> V4HomeFace,
    val macName: () -> String,
    val phoneName: () -> String,
    val waitingRequests: () -> Int,
    val alerts: (String) -> List<HomeAlert>,
) {
    private var following = refreshers

    fun follow(run: () -> Unit) { following += run }

    fun <T> live(read: () -> T, kind: (T) -> Any? = { it }, write: (View, T) -> Unit = { _, _ -> }, build: (T) -> View): View {
        var inside = ArrayList<() -> Unit>()
        val row = ProductLive(read, kind, write, ProductLive.Companion::swap) { value ->
            val outside = following
            inside = ArrayList()
            following = inside
            try { build(value) } finally { following = outside }
        }
        follow {
            row.refresh()
            inside.toList().forEach { it() }
        }
        return row.view
    }

    fun <V : View> whileTrue(row: V, usable: () -> Boolean): V {
        follow { if (row.isEnabled != usable()) ui.enabled(row, usable()) }
        return ui.enabled(row, usable())
    }

    fun go(target: String) {
        when (target) {
            CONNECTION -> openConnection()
            GUARD -> activity.startActivity(Intent(activity, GuardSettingsActivity::class.java))
            REQUESTS -> activity.startActivity(ProductPermissionRequestActivity.intent(activity))
            ADB -> ProductAccess.openAdbSettings(activity)
            FIRST -> ProductConnectGuideActivity.start(activity, another = false)
            ANOTHER -> ProductConnectGuideActivity.start(activity, another = true)
            else -> open(target)
        }
    }

    companion object {
        const val CONNECTION = "@connection"
        const val GUARD = "@guard"
        const val REQUESTS = "@requests"
        const val ADB = "@adb"
        const val FIRST = "@first"
        const val ANOTHER = "@another"
        val screens = setOf(CONNECTION, GUARD, REQUESTS, ADB, FIRST, ANOTHER)
    }
}
