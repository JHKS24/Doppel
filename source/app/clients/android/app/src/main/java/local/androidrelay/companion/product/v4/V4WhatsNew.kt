package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.WhatsNewEdition
import local.androidrelay.companion.product.WhatsNewGroup

internal class V4WhatsNew(activity: Activity, ui: ProductComponents) : V4DoppParts(activity, ui) {
    private val title = UiText.text("업데이트로 바뀐 점")

    fun show(editions: List<WhatsNewEdition>, closed: () -> Unit): Dialog = ui.sheet(title,
        content = stack(24) {
            add(heading(editions.singleOrNull()))
            editions.forEach { add(edition(it, named = editions.size > 1)) }
        },
        actions = listOf(ProductDialogAction(UiText.text("닫기")) { closed() }), onCancel = closed, headed = false)

    private fun heading(only: WhatsNewEdition?) = LinearLayout(activity).apply {
        addView(ui.heading(title), LinearLayout.LayoutParams(0, -2, 1f))
        if (only != null) addView(small(only.version).numbers(), LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(12) })
    }

    private fun edition(edition: WhatsNewEdition, named: Boolean) = stack(20) {
        if (named) add(words(edition.version, strong = true).numbers().apply { isAccessibilityHeading = true })
        edition.groups.forEach { add(topic(it)) }
    }

    private fun topic(group: WhatsNewGroup) = LinearLayout(activity).apply {
        addView(glyph(group.topic.glyph, theme.link), LinearLayout.LayoutParams(dp(24), dp(24)))
        addView(stack(8) {
            add(words(UiText.text(group.topic.title), strong = true).apply { isAccessibilityHeading = true })
            group.lines.forEach { add(small(it)) }
        }, LinearLayout.LayoutParams(0, -2, 1f).apply { marginStart = dp(12) })
    }
}
