package local.androidrelay.companion.product.v4

import android.app.Activity
import android.content.Intent
import android.provider.Settings
import android.view.View
import android.widget.CompoundButton
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.DoppAlert
import local.androidrelay.companion.product.DoppAlertWay
import local.androidrelay.companion.product.DoppAppPriority
import local.androidrelay.companion.product.DoppPhoneApp
import local.androidrelay.companion.product.DoppReminderBook
import local.androidrelay.companion.product.DoppReminders
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.relay.DoppPhoneFailure

internal class V4NoticeRules(
    private val activity: Activity,
    private val ui: ProductComponents,
    private val sheets: V4NoticeSheets,
    private val go: (String) -> Unit,
) {
    private fun alertState(): List<Any?> {
        val choice = DoppAlert.choice(activity)
        return listOf(choice, choice.dnd && DoppAlert.alarmsBlocked(activity))
    }

    fun fill(page: ProductPage) {
        var order = emptyList<String>()
        val icons = V4AppIcons(activity, ui, page)
        page.body.addView(V4Following(activity, ::alertState, ::alert), LinearLayout.LayoutParams(-1, -2))
        page.body.addView(V4Following(activity, { DoppReminders.book(activity).let { Triple(it.enabled, it.apps, it.queue.isEmpty()) } }) { list ->
            icons.clear()
            order = apps(list, DoppReminders.book(activity), order, icons)
        }, LinearLayout.LayoutParams(-1, -2))
    }

    private fun alert(list: LinearLayout) {
        val choice = DoppAlert.choice(activity)
        val way = UiText.text("알림 방식")
        val dnd = UiText.text("방해 금지 중에도 알리기")
        list.addView(ui.panel(*listOfNotNull(
            ui.choiceBlock(way, ui.segments(DoppAlertWay.entries.map { UiText.text(it.title) }, choice.way.ordinal, way) {
                DoppAlert.setWay(activity, DoppAlertWay.entries[it])
                redraw(list)
            }),
            ui.switchRow(dnd, choice.dnd, UiText.text("미리 알림, 출발 알림, 나를 찾는 알림에만 적용돼요.")) {
                DoppAlert.setDnd(activity, it)
                redraw(list)
            },
            if (choice.dnd) UiText.text("방해 금지 중 알림 방식").let { title ->
                ui.choiceBlock(title, ui.segments(listOf(UiText.text("진동"), UiText.text("소리")), if (choice.dndSound) 1 else 0, title) {
                    DoppAlert.setDndSound(activity, it == 1)
                    redraw(list)
                })
            } else null,
            if (choice.dnd && DoppAlert.alarmsBlocked(activity)) ui.messageRow(UiText.text("폰의 방해 금지에서 알람도 꺼져 있어 울리지 않아요."),
                UiText.text("설정 열기"), ::openDnd) else null,
        ).toTypedArray()))
    }

    private fun redraw(list: LinearLayout) = (list as V4Following).draw()

    private fun openDnd() {
        val opened = DoppPhoneFailure.ACTION.attempt { activity.startActivity(Intent(Settings.ACTION_ZEN_MODE_PRIORITY_SETTINGS)) }
        if (opened.isFailure) DoppPhoneFailure.ACTION.attempt { activity.startActivity(Intent("android.settings.ZEN_MODE_SETTINGS")) }
    }

    private fun apps(list: LinearLayout, book: DoppReminderBook, placed: List<String>, icons: V4AppIcons): List<String> {
        list.addView(ui.sectionCaption(UiText.text("읽을 앱")))
        val apps = book.apps
        val away = when {
            apps == null -> UiText.text("여기서 앱을 고르려면 Mac 앱을 업데이트해 주세요.")
            !book.enabled -> UiText.text("Mac에서 ‘알림 알아서 챙기기’와 ‘폰에서도 알리기’를 켜면 여기에 보여요.")
            apps.isEmpty() -> UiText.text("알림을 보낸 앱이 여기에 보여요.")
            else -> null
        }
        if (away != null || apps == null) {
            list.addView(ui.panel(ui.row(away.orEmpty())))
            return placed
        }
        val names = java.text.Collator.getInstance()
        val order = compareBy<DoppPhoneApp> { app -> placed.indexOf(app.id).let { if (it < 0) placed.size else it } }
            .thenByDescending { it.enabled }.thenComparator { a, b -> names.compare(a.name, b.name) }
        val shown = apps.sortedWith(order)
        list.addView(ui.panel(*shown.map { row(it, list, icons) }.toTypedArray()).apply { startLines(ICON_LINE) })
        list.addView(ui.note(UiText.text("꺼도 알림은 그대로 와요.")))
        if (book.queue.isNotEmpty()) list.addView(ui.note(UiText.text("Mac에 연결되면 반영돼요.")))
        return shown.map { it.id }
    }

    private fun row(app: DoppPhoneApp, list: LinearLayout, icons: V4AppIcons): View {
        val profile = app.profile?.let { UiText.text(it) }
        val importance = if (app.enabled) UiText.format("중요도 {0}", UiText.text(app.priority.title, "priority")) else null
        val detail = listOfNotNull(profile, importance).joinToString(", ")
        return ui.row(app.name, detail, switch(app, list), leading = icons.view(app)) {
            go(V4Destinations.app(app.id))
        }.apply { contentDescription = listOfNotNull(app.name, profile, importance).joinToString(", ") }
    }

    private fun switch(app: DoppPhoneApp, list: LinearLayout): CompoundButton {
        val name = listOfNotNull(app.name, app.profile?.let { UiText.text(it) }).joinToString(", ")
        return ui.toggle(app.enabled, UiText.format("{0} 알림 읽기", name)) { choose(list, app.id, if (it) DoppAppPriority.NORMAL else DoppAppPriority.EXCLUDED) }
    }

    private fun choose(list: LinearLayout, id: String, priority: DoppAppPriority) {
        val failure = DoppReminders.choose(activity, id, priority) ?: return
        redraw(list)
        sheets.result(failure)
    }

    fun appName(id: String) = DoppReminders.book(activity).apps?.firstOrNull { it.id == id }?.name ?: UiText.text("알림 규칙")

    fun fillApp(page: ProductPage, id: String) {
        fun app() = DoppReminders.book(activity).takeIf { it.enabled }?.apps?.firstOrNull { it.id == id }
        page.body.addView(V4Following(activity, { listOf(app(), DoppReminders.book(activity).queue.isEmpty()) }) { list ->
            val app = app()
            if (app == null) {
                list.addView(ui.empty(UiText.text("알림을 보낸 앱이 여기에 보여요.")))
                return@V4Following
            }
            list.addView(ui.panel(ui.row(UiText.text("알림 읽기"), app.profile?.let { UiText.text(it) }.orEmpty(), switch(app, list))))
            if (app.enabled) {
                list.addView(ui.sectionCaption(UiText.text("중요도")))
                list.addView(ui.panel(*DoppAppPriority.entries.filter { it != DoppAppPriority.EXCLUDED }.map { priority ->
                    ui.choiceRow(UiText.text(priority.title, "priority"), priority == app.priority) { choose(list, app.id, priority) }
                }.toTypedArray()))
                list.addView(ui.note(UiText.text("높을수록 모은 알림에서 위에 보여요.")))
            } else list.addView(ui.note(UiText.text("꺼도 알림은 그대로 와요.")))
            if (DoppReminders.book(activity).queue.isNotEmpty()) list.addView(ui.note(UiText.text("Mac에 연결되면 반영돼요.")))
        }, LinearLayout.LayoutParams(-1, -2))
    }

    private companion object { const val ICON_LINE = 66 }
}
