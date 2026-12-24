package local.androidrelay.companion.product.v4

import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.AppAppearance
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.*
import local.androidrelay.companion.relay.RelayConfigurationStore

internal class V4SettingsPage(private val host: V4PageHost, private val access: V4FeatureAccess) {
    private val activity = host.activity
    private val settings = host.settings
    private val ui = host.ui
    private val theme = ui.theme

    fun build(): LinearLayout = ui.column().apply {
        V4SettingsLayout.groups.forEachIndexed { index, group ->
            if (group.title != null) addView(ui.sectionCaption(UiText.text(group.title))) else if (index > 0) addView(ui.space(14))
            addView(if ("features" in group.rows) work(group.rows) else ui.panel(*group.rows.map(::entry).toTypedArray()))
        }
    }

    private fun title(id: String) = UiText.text(V4SettingsLayout.titles.getValue(id))

    private fun work(rows: List<String>): View = host.live({ V4Features.order.associateWith(access::status) }) { states ->
        val count = states.values.count { it == ProductState.ON }
        val features = ui.row(title("features"), value = UiText.format("{0}개 중 {1}개", states.size, count)) { host.go(V4Tab.FEATURES.id) }
        ui.panel(*rows.flatMap { id ->
            if (id == "features") listOf(features) + missingRows(V4FeatureAccess.missing(states::getValue)) else listOf(entry(id))
        }.toTypedArray())
    }

    private fun missingRows(missing: List<String>): List<View> = if (missing.size > V4FeatureAccess.LISTED) listOf(
        ui.row(UiText.format("{0}개 기능에 권한이 필요해요", missing.size)) { host.go(V4Tab.FEATURES.id) }
            .apply { showDetail(missing.joinToString(", ", transform = V4Features::title), theme.warning) },
    ) else missing.map { feature ->
        ui.row(UiText.format("{0} 권한이 필요해요", V4Features.title(feature))) {
            host.callbacks.requestAccess(feature)
        }
    }

    private fun entry(id: String): View = when (id) {
        "connection" -> mac()
        "rules" -> valued(id, { DoppReminders.book(activity).apps?.count { it.enabled } }, { count ->
            count?.let { UiText.format("앱 {0}개", it) }
        }) { host.go(V4Destinations.RULES) }
        "helper" -> valued(id, { dopp() }, { it }) { host.go(V4Destinations.settings(id)) }
        "mode" -> mode()
        "accent" -> ProductAccent.current(settings.prefs).let { chosen ->
            ui.choiceBlock(title(id), ui.swatches(chosen) { ProductAccent.set(settings, it) }, UiText.text(chosen.label), gap = 6)
        }
        "language" -> ui.row(title(id), value = if (UiText.language == "en") "English" else UiText.text("한국어"),
            mark = ProductMark.CHOOSE, action = { UiText.choose(activity) })
        "homeedit" -> ui.row(title(id), action = { host.go(V4Destinations.HOME_EDIT) })
        "phone" -> ui.valueRow(title(id), host.phoneName())
        "storage" -> storage()
        "about" -> valued(id, { CompanionUpdateCheckResult.hasOffer(RelayConfigurationStore.primaryPairingID(activity)) }, { if (it) UiText.text("새 버전 있음") else ProductAppVersion.label(activity) }) {
            host.go(V4Destinations.settings(id))
        }
        "guard" -> ui.row(title(id), action = { host.go(V4PageHost.GUARD) })
        else -> ui.row(title(id), action = { host.go(V4Destinations.settings(id)) })
    }

    private fun <T> valued(id: String, read: () -> T, words: (T) -> String?, action: () -> Unit): View {
        var shown = read()
        val row = ui.row(title(id), value = words(shown), action = action)
        host.follow {
            val next = read()
            if (next != shown) { shown = next; row.showValue(words(next)) }
        }
        return row
    }

    private fun dopp(): String = HelperWords.nextRoute(HelperScreenModel.state.settings)

    private data class Mac(val name: String?, val detail: String, val kind: MacKind)

    private fun readMac(): Mac {
        val saved = runCatching { RelayConfigurationStore.loadProfiles(activity).size }.getOrDefault(0)
        if (saved == 0 && RelayConfigurationStore.readFailure == null) return Mac(null, "", MacKind.LAPTOP)
        val state = host.face().line
        val name = host.macName()
        return Mac(name, if (saved > 1) UiText.format("{0}, 저장된 Mac {1}대", state, saved) else state, MacKind.of(ProductRuntime.macBattery, RelayConfigurationStore.primaryPairingID(activity)?.let { ProductHomeLayout.macKind(activity, it) }, name))
    }

    private fun mac(): View = host.live(::readMac, { it.name to it.kind }, { row, mac -> (row as ProductRow).showDetail(mac.detail) }) { mac ->
        val picture = ProductMacPicture(activity, theme, ProductMacPicture.Look.CARD, .55f).apply { kind = mac.kind }
        if (mac.name == null) ui.leadRow(UiText.text("Mac 연결하기"), UiText.text("처음 한 번만 USB로 연결해요"), picture) { host.go(V4PageHost.FIRST) }
        else ui.leadRow(mac.name, mac.detail, picture) { host.go(V4PageHost.CONNECTION) }
    }

    private fun mode(): View {
        val values = listOf(AppAppearance.SYSTEM, AppAppearance.LIGHT, AppAppearance.DARK)
        val title = title("mode")
        return ui.choiceBlock(title, ui.segments(values.map(AppAppearance::label), values.indexOf(AppAppearance.current(activity)), title) {
            AppAppearance.select(activity, values[it])
        })
    }

    private fun storage(): View {
        val row = ui.row(title("storage"), action = { host.go(V4Destinations.settings("storage")) })
        val draw: () -> Unit = { row.showValue(ProductStorageModel.snapshot?.takeUnless { ProductStorageModel.readFailed }?.let { ProductSize.text(it.totalBytes, ProductStorage.UNIT) }) }
        row.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) { ProductStorageModel.addListener(draw); draw() }
            override fun onViewDetachedFromWindow(view: View) { ProductStorageModel.removeListener(draw) }
        })
        return row
    }
}
