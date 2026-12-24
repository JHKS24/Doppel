package local.androidrelay.companion.product.v4

import android.app.Activity
import android.os.Bundle
import android.view.View
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.DoppSortedGroups
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductPage

internal class V4Notices(activity: Activity, private val ui: ProductComponents, private val go: (String) -> Unit, private val saved: Bundle?) {
    private val sheets = V4NoticeSheets(activity, ui, go)
    private val today = V4TodayPage(activity, ui, sheets, go, saved)
    private val rules = V4NoticeRules(activity, ui, sheets, go)

    fun save() = Bundle().also { today.save(it); sheets.save(it) }

    fun reopen() { saved?.let(sheets::restore) }

    fun dismiss() = sheets.dismiss()

    fun show(sorted: Boolean) {
        today.choose(sorted)
        go(V4Destinations.TODAY)
    }

    fun arrive(sorted: Boolean) {
        show(sorted)
        sheets.arrive()
    }

    fun title(destination: String): String? = when (destination) {
        V4Destinations.TODAY -> UiText.text("오늘")
        V4Destinations.RULES -> UiText.text("알림 규칙")
        else -> V4Destinations.groupOf(destination)?.let { UiText.text(DoppSortedGroups.title(it)) } ?: V4Destinations.appOf(destination)?.let(rules::appName)
    }

    fun end(destination: String): List<View> = if (destination != V4Destinations.TODAY) emptyList()
        else listOf(ui.iconButton("list", UiText.text("알림 규칙")) { go(V4Destinations.RULES) })

    fun fill(destination: String, page: ProductPage): Boolean {
        val group = V4Destinations.groupOf(destination)
        val app = V4Destinations.appOf(destination)
        when {
            destination == V4Destinations.TODAY -> today.fill(page)
            destination == V4Destinations.RULES -> rules.fill(page)
            group != null -> today.fillGroup(page, group)
            app != null -> rules.fillApp(page, app)
            else -> return false
        }
        return true
    }
}
