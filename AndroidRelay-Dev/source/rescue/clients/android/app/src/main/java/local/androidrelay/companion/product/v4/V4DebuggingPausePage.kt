package local.androidrelay.companion.product.v4

import android.Manifest
import android.content.pm.PackageManager
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.adb.DebuggingPause
import local.androidrelay.companion.guard.DebuggingPauseWatch
import local.androidrelay.companion.product.DoppAppPriority
import local.androidrelay.companion.product.DoppPhoneApp
import local.androidrelay.companion.product.ProductApps
import java.text.Collator
import kotlin.concurrent.thread

internal class V4DebuggingPausePage(private val host: V4PageHost) : LinearLayout(host.activity) {
    private data class State(val on: Boolean, val settings: Boolean, val accessibility: Boolean) {
        val ready get() = settings && accessibility
    }

    private val activity = host.activity
    private val ui = host.ui
    private val icons = V4AppIcons(activity, ui, this)
    private val list = ui.column()
    private val note = ui.note(UiText.text("고른 앱을 여는 동안 USB와 무선 디버깅을 끄고, 홈 화면으로 가면 다시 켜요.") + " " +
        UiText.text("다시 켤 때 허용 창이 뜨면 ‘이 네트워크에서 항상 허용’을 체크하고 허용해 주세요.") + " " +
        UiText.text("그때 폰이 Wi-Fi에 없거나 무선 디버깅을 꺼 두었으면 Mac에서 폰 화면을 볼 준비를 다시 해야 할 수 있어요."))
    private var apps: List<DoppPhoneApp>? = null
    private var listed: Boolean? = null

    init {
        orientation = VERTICAL
        clipChildren = false
        clipToPadding = false
        addView(host.live(::state, build = ::choice))
        addView(note)
        addView(list)
        host.follow(::showApps)
        showApps()
    }

    private fun state() = State(DebuggingPause.enabled(activity),
        activity.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED,
        DebuggingPause.serviceOn(activity))

    private fun choice(state: State): View = ui.panel(*listOfNotNull(
        ui.enabled(ui.switchRow(UiText.text("고른 앱에서 끄기"), state.on) {
            if (it != DebuggingPause.enabled(activity)) {
                DebuggingPause.setEnabled(activity, it)
                showApps()
            }
        }, state.on || state.ready),
        if (state.settings) null else ui.messageRow(UiText.text("디버깅을 끄고 켜려면 ADB 페어링이 필요해요."), UiText.text("열기")) { host.go(V4PageHost.ADB) },
        if (state.accessibility) null else ui.messageRow(UiText.text("앱이 열린 것을 알려면 접근성이 필요해요."), UiText.text("열기")) { host.go(V4PageHost.GUARD) },
    ).toTypedArray())

    private fun showApps() {
        val on = DebuggingPause.enabled(activity)
        if (on && apps == null) return load()
        if (on == listed) return
        listed = on
        icons.clear()
        list.removeAllViews()
        val shown = apps.orEmpty()
        if (!on || shown.isEmpty()) return
        val chosen = DebuggingPause.apps(activity)
        val rows = shown.sortedByDescending { it.pkg in chosen }.map { app ->
            app.name to ui.switchRow(app.name, app.pkg in chosen, leading = icons.view(app)) { DebuggingPause.setApp(activity, app.pkg, it) }
        }
        val panel = ui.panel(*rows.map { it.second }.toTypedArray()).apply { startLines(ICON_LINE) }
        val none = ui.empty(UiText.text("찾는 앱이 없어요")).apply { visibility = View.GONE }
        list.addView(search { query ->
            rows.forEach { (name, row) -> row.show(V4SettingsIndex.has(name, query)) }
            val found = rows.any { it.second.visibility == View.VISIBLE }
            panel.show(found)
            none.show(!found)
            note.show(query.isBlank())
        })
        list.addView(panel)
        list.addView(none)
    }

    private fun View.show(on: Boolean) { visibility = if (on) View.VISIBLE else View.GONE }

    private fun search(changed: (String) -> Unit): View = LinearLayout(activity).apply {
        gravity = Gravity.CENTER_VERTICAL
        background = ui.theme.rounded(ui.theme.surface, 16)
        setPadding(ui.theme.dp(16), ui.theme.dp(4), ui.theme.dp(16), ui.theme.dp(4))
        layoutParams = LayoutParams(-1, -2).apply { topMargin = ui.theme.dp(20); bottomMargin = ui.theme.dp(12) }
        addView(ui.rowSymbol("search", room = 35))
        addView(ui.searchField(UiText.text("앱 검색"), "", changed), LayoutParams(0, -2, 1f))
    }

    private fun load() {
        val app = activity.applicationContext
        thread(name = "debugging-pause-apps") {
            val hidden = DebuggingPauseWatch.homeApps(app.packageManager) + app.packageName
            val found = ProductApps.list(app).getJSONArray("applications").let { items ->
                (0 until items.length()).map(items::getJSONObject).map { it.getString("packageName") to it.getString("name") }
            }.filter { it.first !in hidden }
            val names = Collator.getInstance()
            val sorted = found.sortedWith { a, b -> names.compare(a.second, b.second) }
                .map { (pkg, name) -> DoppPhoneApp(pkg, pkg, name, null, DoppAppPriority.NORMAL) }
            post { apps = sorted; showApps() }
        }
    }

    companion object {
        private const val ICON_LINE = 66

        fun value(activity: android.app.Activity): String =
            if (DebuggingPause.enabled(activity)) UiText.format("앱 {0}개", DebuggingPause.installed(activity)) else UiText.text("꺼짐")
    }
}
