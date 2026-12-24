package local.androidrelay.companion.product.v4

import android.view.View
import android.widget.EditText
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductDiagnosticsPage
import local.androidrelay.companion.product.ProductLoadPage
import local.androidrelay.companion.product.ProductStoragePage
import local.androidrelay.companion.product.ProductUpdatePage

internal class V4SettingsPages(private val host: V4PageHost, query: String) {
    private val access = V4FeatureAccess(host.activity, host.settings)
    private val features = V4FeaturePages(host, access)
    private val settings = V4SettingsPage(host, access)
    private val search = V4SettingsSearch(host, query)
    val query get() = search.query

    fun title(destination: String): String? = when {
        destination == V4Tab.FEATURES.id -> UiText.text(V4SettingsLayout.titles.getValue("features"))
        destination == V4Destinations.settings(V4SettingsSearch.ID) -> UiText.text("설정에서 찾기")
        else -> V4Destinations.featureOf(destination)?.let(V4Features::title)
            ?: V4Destinations.settingsOf(destination)?.let { V4SettingsLayout.titles[it] }?.let { UiText.text(it) }
    }

    fun page(destination: String): LinearLayout {
        V4Destinations.featureOf(destination)?.let { return features.page(it) }
        return when (V4Destinations.settingsOf(destination)) {
            null -> if (destination == V4Tab.FEATURES.id) features.list() else settings.build()
            V4SettingsSearch.ID -> search.page()
            V4SettingsLayout.ACCESS -> features.accessPage()
            "storage" -> ProductStoragePage(host.activity, host.ui)
            "monitor" -> ProductLoadPage(host.activity, host.ui)
            "about" -> ProductUpdatePage(host.activity, host.settings, host.ui)
            V4SettingsLayout.DEBUGGING -> V4DebuggingPausePage(host)
            "diagnostics" -> ProductDiagnosticsPage(host.activity, host.settings, host.ui, host.callbacks::copyDiagnostics)
            else -> settings.build()
        }
    }

    fun end(destination: String): List<View> = if (destination != V4Tab.SETTINGS.id) emptyList()
        else listOf(host.ui.iconButton("search", UiText.text("설정에서 찾기")) {
            search.query = ""
            host.go(V4Destinations.settings(V4SettingsSearch.ID))
        })

    fun field(destination: String): EditText? =
        if (destination == V4Destinations.settings(V4SettingsSearch.ID)) search.field() else null
}
