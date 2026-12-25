package local.androidrelay.companion.product.v4

import android.app.Activity
import android.os.Build
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.CompoundButton
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.DoppLevel
import local.androidrelay.companion.product.DoppReminderAction
import local.androidrelay.companion.product.DoppReminderBook
import local.androidrelay.companion.product.DoppReminderItem
import local.androidrelay.companion.product.DoppReminderRules
import local.androidrelay.companion.product.DoppReminders
import local.androidrelay.companion.product.DoppSortedGroups
import local.androidrelay.companion.product.DoppSortedRecord
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductReach
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductType
import local.androidrelay.companion.relay.DoppPhoneFailure

internal class V4NoticeRows(private val activity: Activity, private val ui: ProductComponents, private val sheets: V4NoticeSheets) {
    private val theme = ui.theme
    private val narrow = theme.roomForControls < NARROW
    private val korean get() = UiText.language == "ko"
    val twentyFour get() = android.text.format.DateFormat.is24HourFormat(activity)

    fun first(item: DoppReminderItem, record: DoppSortedRecord?, book: DoppReminderBook, now: Long, headed: Boolean): View {
        val words = ui.column().apply {
            addView(ui.text(V4NoticeWords.due(item, now, korean, twentyFour), ProductType.VALUE, theme.link, strong = true))
            addView(ui.text(item.title, if (item.title.length > LONG || narrow) ProductType.SHEET else ProductType.PAGE, strong = true),
                LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(4) })
            source(item, record, book)?.let { addView(ui.line(it), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(6) }) }
        }
        return ticked(press(words, item.appID ?: record?.appID) { sheets.thing(item.id) }, done(item)).apply {
            setPadding(0, if (headed) 0 else theme.dp(12), 0, theme.dp(12))
            layoutParams = ui.edge()
        }
    }

    fun thing(item: DoppReminderItem, level: Int, record: DoppSortedRecord?, book: DoppReminderBook, now: Long): View {
        val time = ui.text(V4NoticeWords.due(item, now, korean, twentyFour), ProductType.VALUE, theme.secondary).apply { fontFeatureSettings = "tnum" }
        val words = ui.column().apply {
            addView(ui.text(item.title, color = if (level == DoppLevel.LOW) theme.secondary else theme.label, strong = level == DoppLevel.HIGH))
            source(item, record, book)?.let { addView(ui.caption(it), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(3) }) }
        }
        val line = LinearLayout(activity).apply {
            if (narrow) {
                orientation = LinearLayout.VERTICAL
                addView(time)
                addView(words, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(3) })
            } else {
                addView(time, LinearLayout.LayoutParams(theme.dp(108), -2).apply { topMargin = theme.dp(2); marginEnd = theme.dp(8) })
                addView(words, LinearLayout.LayoutParams(0, -2, 1f))
            }
        }
        val row = press(line, item.appID ?: record?.appID) { sheets.thing(item.id) }
        if (level == DoppLevel.HIGH && Build.VERSION.SDK_INT >= 30) row.stateDescription = UiText.text("중요")
        return ticked(row, done(item))
    }

    fun notice(record: DoppSortedRecord, now: Long, waiting: Boolean = false): View {
        val name = V4NoticeWords.name(record)
        val time = ui.caption(DoppReminderRules.stamp(record.date, now, korean, twentyFour)).apply { fontFeatureSettings = "tnum" }
        val head = ui.text(if (name == record.app) name else ui.noted(name, record.app), strong = true)
        val low = record.level(now) == DoppLevel.LOW
        val words = ui.column().apply {
            if (narrow) {
                addView(head)
                addView(time, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(3) })
            } else addView(LinearLayout(activity).apply {
                addView(head, LinearLayout.LayoutParams(0, -2, 1f))
                addView(time, LinearLayout.LayoutParams(-2, -2).apply { marginStart = theme.dp(12) })
            })
            fun under(view: View, top: Int = 3) = addView(view, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(top) })
            under(ui.text(record.line, ProductType.VALUE, if (low) theme.secondary else theme.label), 4)
            V4NoticeWords.detail(record)?.let { under(ui.caption(it)) }
            DoppSortedGroups.did(record.did)?.takeIf { record.group == "plans" }?.let { did ->
                under(ui.caption(UiText.text(did)))
            }
        }
        val body = press(words, record.appID, if (waiting) INSIDE else EDGE) { sheets.notice(record.id) }
        val content = sheets.reminder(record)?.let { add ->
            ui.column().apply {
                addView(body)
                addView(ui.link(UiText.text("미리 알림 추가"), add), LinearLayout.LayoutParams(-2, -2).apply {
                    marginStart = theme.dp(EDGE - INSIDE)
                    topMargin = -theme.dp(8)
                })
            }
        } ?: body
        if (!waiting) return content
        return ticked(content, tick(UiText.format("{0}, 읽음으로 표시", name)) { DoppReminders.see(activity, record.id) })
    }

    private fun done(item: DoppReminderItem) = tick(UiText.format("{0} 완료로 표시", item.title)) {
        DoppReminders.act(activity, item.id, DoppReminderAction.DONE)
    }

    private fun tick(label: String, run: () -> DoppPhoneFailure?): View {
        lateinit var check: CompoundButton
        check = ui.check(false, label) { on ->
            if (on) run()?.let {
                check.isChecked = false
                sheets.result(it)
            }
        }
        return check
    }

    private fun ticked(content: View, check: View) = LinearLayout(activity).apply {
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = theme.dp(60)
        addView(content, LinearLayout.LayoutParams(0, -2, 1f))
        addView(check, LinearLayout.LayoutParams(-2, -2).apply { marginStart = theme.dp(4); marginEnd = theme.dp(ProductTheme.GUTTER) - theme.dp(3) })
        touchDelegate = ProductReach(this, { it.set(content.right, 0, width, height) }) { listOf(check) }
    }

    private fun press(content: View, appID: String?, end: Int = INSIDE, open: () -> Unit) = LinearLayout(activity).apply {
        minimumHeight = theme.dp(60)
        gravity = Gravity.CENTER_VERTICAL
        isFocusable = true
        background = theme.rowRipple()
        setPadding(theme.dp(EDGE), theme.dp(12), theme.dp(end), theme.dp(12))
        setOnClickListener { open() }
        addView(content, LinearLayout.LayoutParams(-1, -2))
        val app = DoppReminders.book(activity).apps?.firstOrNull { it.id == appID } ?: return@apply
        setOnLongClickListener { sheets.openApp(app.id); true }
        accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.removeAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_LONG_CLICK)
                info.addAction(AccessibilityNodeInfo.AccessibilityAction(AccessibilityNodeInfo.ACTION_LONG_CLICK, UiText.text("이 앱의 알림 규칙")))
            }
        }
    }

    private fun source(item: DoppReminderItem, record: DoppSortedRecord?, book: DoppReminderBook): String? {
        val travel = book.travelPending(item.id) ?: item.travel
        return (V4NoticeWords.source(item, record) + listOfNotNull(travel?.takeIf { it > 0 }?.let { UiText.format("가는 데 {0}", DoppReminderRules.travelWords(it)) }))
            .joinToString(", ").takeIf { it.isNotEmpty() }
    }

    private companion object {
        const val NARROW = 300
        const val LONG = 16
        const val EDGE = 24
        const val INSIDE = 8
    }
}
