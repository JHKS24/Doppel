package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.content.Intent
import android.graphics.Color
import android.graphics.Typeface
import android.net.Uri
import android.provider.Settings
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.DoppReminderAction
import local.androidrelay.companion.product.DoppReminderItem
import local.androidrelay.companion.product.DoppLevel
import local.androidrelay.companion.product.DoppLook
import local.androidrelay.companion.product.DoppReminderRules
import local.androidrelay.companion.product.DoppReminders
import local.androidrelay.companion.product.DoppSortedGroups
import local.androidrelay.companion.product.ProductGlyphView

internal class V4DoppReminders(private val activity: Activity, private val palette: V4Palette, private var sortedTab: Boolean = false) {
    private var week = false
    private val opened = HashSet<String>()
    private val whole = HashSet<String>()
    private val tabs = LinearLayout(activity)
    private val theme = palette.theme
    private fun dp(n: Int) = theme.dp(n)
    private fun text(value: String, size: Float, color: Int, medium: Boolean = false) = TextView(activity).apply {
        text = value
        textSize = size
        setTextColor(color)
        if (medium) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    }
    private val list = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        minimumHeight = dp(248)
        setPadding(dp(20), dp(8), dp(20), dp(24))
    }
    private var stop: (() -> Unit)? = null

    fun show(): Dialog {
        lateinit var dialog: Dialog
        val header = LinearLayout(activity).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(20), dp(12), dp(4), dp(12))
            addView(text(UiText.text("Dopp 알림"), 20f, theme.label), LinearLayout.LayoutParams(0, -2, 1f))
            addView(FrameLayout(activity).apply {
                contentDescription = UiText.text("닫기")
                background = theme.ripple(Color.TRANSPARENT, 24, stroke = null)
                isFocusable = true
                setOnClickListener { dialog.dismiss() }
                addView(ProductGlyphView(activity, "close", theme.label), FrameLayout.LayoutParams(dp(22), dp(22), Gravity.CENTER))
            }, LinearLayout.LayoutParams(dp(48), dp(48)))
        }
        val column = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(header)
            addView(tabs.apply { setPadding(dp(16), 0, dp(16), 0) }, LinearLayout.LayoutParams(-1, -2))
            addView(View(activity).apply { setBackgroundColor(palette.line) }, LinearLayout.LayoutParams(-1, 1))
            addView(ScrollView(activity).apply { addView(list, FrameLayout.LayoutParams(-1, -2)) }, LinearLayout.LayoutParams(-1, -2, 1f))
        }
        dialog = V4Sheet.panel(activity, theme, palette.surface, column, onDismiss = { stop?.invoke(); stop = null })
        column.accessibilityPaneTitle = UiText.text("Dopp 알림")
        draw()
        stop = DoppReminders.observe { draw() }
        list.viewTreeObserver.addOnWindowFocusChangeListener { focused -> if (focused && stop != null) draw() }
        return dialog
    }

    private fun tab(label: String, selected: Boolean, click: () -> Unit) = LinearLayout(activity).apply {
        orientation = LinearLayout.VERTICAL
        gravity = Gravity.CENTER_HORIZONTAL
        isClickable = true; isFocusable = true
        isSelected = selected
        background = theme.ripple(Color.TRANSPARENT, 12, stroke = null)
        setOnClickListener { click() }
        addView(text(label, 15f, if (selected) theme.accent else theme.secondary, true).apply {
            gravity = Gravity.CENTER
            minHeight = dp(44)
            setPadding(dp(12), 0, dp(12), 0)
        })
        addView(View(activity).apply { setBackgroundColor(if (selected) theme.accent else Color.TRANSPARENT) },
            LinearLayout.LayoutParams(-1, dp(2)))
    }

    private fun drawTabs() {
        tabs.removeAllViews()
        tabs.addView(tab(UiText.text("챙긴 일"), !sortedTab) { sortedTab = false; draw() })
        tabs.addView(tab(UiText.text("분류"), sortedTab) { sortedTab = true; draw() })
    }

    private fun draw() {
        drawTabs()
        list.removeAllViews()
        val book = DoppReminders.book(activity)
        val now = System.currentTimeMillis()
        if (!book.enabled) {
            list.addView(note(UiText.text("Mac에서 알림 알아서 챙기기를 켜면 여기에 보여요.")), block(16))
            return
        }
        if (sortedTab) { drawSorted(book, now); return }
        if (!DoppReminders.exactAllowed(activity)) list.addView(exactLine(), block(8))
        if (book.queue.isNotEmpty()) list.addView(note(UiText.text("Mac에 연결되면 반영돼요.")), block(8))
        val records = book.records
        val byEntry = records.filter { it.entry != null }.associateBy { it.entry }
        val mine = DoppSortedGroups.findsMeToday(records, book.visible, now, DoppReminderRules.dayEnd(now) - 86_400_000L)
        if (mine.isNotEmpty()) {
            list.addView(header(UiText.text("나를 찾는 것") + " " + mine.size, mine.any { it.level(now) == DoppLevel.HIGH }), block(16))
            mine.forEach { list.addView(sortedRow(it, DoppSortedGroups.MINE, now, seenButton = true), block(8)) }
        }
        val level = { item: DoppReminderItem -> DoppLevel.of(item, byEntry[item.id], now) }
        val shown = DoppLevel.order(book.visible, now, level, { it.due }, { it.due })
        if (shown.isEmpty()) {
            if (mine.isEmpty()) list.addView(note(UiText.text("Mac의 Dopp가 챙긴 일이 여기에 보여요.")), block(16))
            return
        }
        val (today, later) = shown.partition { DoppReminderRules.today(it.due, now) || it.due < now }
        section(UiText.text("오늘"), today, level, byEntry)
        section(UiText.text("다가오는 일"), later, level, byEntry)
    }

    private fun header(title: String, high: Boolean) = text(title, 13f, if (high) DoppLook.high(dark) else theme.secondary, true).apply {
        setPadding(dp(4), 0, dp(4), 0)
    }

    private val dark: Boolean get() = theme.dark

    private fun icon(pkg: String?, app: String): View {
        val edge = dp(32)
        val drawable = DoppLook.icon(activity, pkg)
        val view: View = if (drawable != null) android.widget.ImageView(activity).apply {
            setImageDrawable(drawable)
            scaleType = android.widget.ImageView.ScaleType.FIT_CENTER
        } else text(app.trim().take(1).uppercase(), 15f, theme.secondary, true).apply {
            gravity = Gravity.CENTER
            background = theme.rounded(palette.line, 8)
        }
        view.contentDescription = app
        view.layoutParams = LinearLayout.LayoutParams(edge, edge)
        return view
    }

    private fun doppRow(
        level: Int, pkg: String?, app: String, title: String, person: String?, rest: String, details: List<String>, time: String?,
        click: (() -> Unit)? = null, actions: List<View> = emptyList(),
    ) = LinearLayout(activity).apply {
        orientation = LinearLayout.HORIZONTAL
        minimumHeight = dp(56)
        val high = level == DoppLevel.HIGH
        val fill = if (high) DoppLook.wash(dark, palette.tile) else palette.tile
        background = if (click != null) theme.ripple(fill, 16, stroke = null) else theme.rounded(fill, 16)
        setPadding(dp(12), dp(12), dp(16), dp(12))
        if (click != null) {
            isClickable = true; isFocusable = true
            setOnClickListener { click() }
        }
        addView(View(activity).apply {
            val color = DoppLook.bar(activity, level, dark)
            background = if (color != null) theme.rounded(color, 2) else null
        }, LinearLayout.LayoutParams(dp(4), LinearLayout.LayoutParams.MATCH_PARENT))
        addView(icon(pkg, app), LinearLayout.LayoutParams(dp(32), dp(32)).apply { leftMargin = dp(12) })
        addView(LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(LinearLayout(activity).apply {
                addView(text(title, 15f, if (level == DoppLevel.LOW) theme.secondary else theme.label).apply {
                    maxLines = 2
                    if (high) typeface = Typeface.create("sans-serif-medium", Typeface.BOLD)
                }, LinearLayout.LayoutParams(0, -2, 1f))
                if (time != null) addView(text(time, 13f, theme.secondary).apply { setPadding(dp(8), 0, 0, 0); fontFeatureSettings = "tnum" })
            })
            val second = android.text.SpannableStringBuilder()
            if (!person.isNullOrBlank()) {
                second.append(person)
                if (high) second.setSpan(android.text.style.ForegroundColorSpan(DoppLook.high(dark)), 0, person.length, 0)
                if (rest.isNotBlank()) second.append(", ")
            }
            second.append(rest)
            if (second.isNotBlank()) addView(TextView(activity).apply {
                text = second
                textSize = 13f
                setTextColor(theme.secondary)
                maxLines = 1
                setPadding(0, dp(4), 0, 0)
            })
            details.forEach { addView(text(it, 13f, theme.secondary).apply { maxLines = 2; setPadding(0, dp(4), 0, 0) }) }
            if (actions.isNotEmpty()) addView(LinearLayout(activity).apply {
                gravity = Gravity.END or Gravity.CENTER_VERTICAL
                actions.forEachIndexed { i, view ->
                    addView(view, LinearLayout.LayoutParams(-2, -2).apply { if (i > 0) leftMargin = dp(8) })
                }
            }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })
        }, LinearLayout.LayoutParams(0, -2, 1f).apply { leftMargin = dp(12) })
    }

    private fun drawSorted(book: local.androidrelay.companion.product.DoppReminderBook, now: Long) {
        list.addView(LinearLayout(activity).apply {
            addView(action(UiText.text("오늘"), if (!week) theme.accent else theme.secondary) { week = false; draw() })
            addView(action(UiText.text("지난 7일"), if (week) theme.accent else theme.secondary) { week = true; draw() })
        }, block(0))
        if (book.queue.any { it.kind == DoppReminderAction.REMIND }) list.addView(note(UiText.text("Mac에 연결되면 반영돼요.")), block(8))
        val since = if (week) now - 7L * 86_400_000L else DoppReminderRules.dayEnd(now) - 86_400_000L
        val groups = DoppSortedGroups.grouped(book.records, since, now)
        if (groups.isEmpty()) {
            list.addView(note(UiText.text("알림이 오면 여기에 종류별로 모여요.")), block(16))
            return
        }
        for ((group, records) in groups.filter { it.first !in DoppSortedGroups.folded }) {
            val red = group == DoppSortedGroups.MINE && records.any { it.level(now) == DoppLevel.HIGH }
            list.addView(text(UiText.text(DoppSortedGroups.title(group)) + " " + records.size, 13f,
                if (red) DoppLook.high(dark) else theme.secondary, true).apply { setPadding(dp(4), dp(8), dp(4), dp(8)) }, block(12))
            records(group, records, now)
        }
        val folded = groups.filter { it.first in DoppSortedGroups.folded }
        if (folded.isNotEmpty()) list.addView(View(activity), block(8))
        for ((group, records) in folded) {
            list.addView(foldRow(group, records.size), block(8))
            if (group in opened) records(group, records, now)
        }
    }

    private fun records(group: String, records: List<local.androidrelay.companion.product.DoppSortedRecord>, now: Long) {
        val shown = if (group in whole) records else records.take(DoppSortedGroups.SHOWN)
        shown.forEach { list.addView(sortedRow(it, group, now), block(8)) }
        if (records.size > shown.size) list.addView(action(UiText.text("모두 보기"), theme.accent) { whole += group; draw() }, block(4))
    }

    private fun foldRow(group: String, count: Int) = LinearLayout(activity).apply {
        val open = group in opened
        val name = UiText.text(DoppSortedGroups.title(group))
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(56)
        setPadding(dp(16), 0, dp(12), 0)
        background = theme.ripple(palette.tile, 16, stroke = null)
        isClickable = true; isFocusable = true
        contentDescription = "$name $count"
        stateDescription = UiText.text(if (open) "펼침" else "접힘")
        setOnClickListener { if (!opened.remove(group)) opened += group; draw() }
        addView(text(name, 15f, theme.label), LinearLayout.LayoutParams(0, -2, 1f))
        addView(text(count.toString(), 15f, theme.secondary).apply { fontFeatureSettings = "tnum" })
        addView(ProductGlyphView(activity, if (open) "down" else "chev", theme.secondary),
            LinearLayout.LayoutParams(dp(18), dp(18)).apply { leftMargin = dp(8) })
    }

    private fun sortedRow(record: local.androidrelay.companion.product.DoppSortedRecord, group: String, now: Long, seenButton: Boolean = false): View {
        val launch = activity.packageManager.getLaunchIntentForPackage(record.pkg)
        val details = ArrayList<String>()
        if (group == "plans" || (group == DoppSortedGroups.MINE && record.group == "plans")) DoppSortedGroups.did(record.did)?.let { details += UiText.text(it) }
        record.detail?.takeIf { it != record.line }?.let { details += it }
        val actions = ArrayList<View>()
        record.meetAt?.let { start -> actions += button(UiText.text("미리 알림에 넣기"), theme.accent) { askTime(record.id, start) } }
        if (record.ask && record.entry != null) actions += button(UiText.text("미리 알림에 넣기"), theme.accent) {
            DoppReminders.act(activity, record.entry, DoppReminderAction.REMIND)
        }
        if (seenButton) actions += button(UiText.text("확인"), theme.label) { DoppReminders.see(activity, record.id) }
        val rest = if (record.who == null || record.sender != record.who) record.sender else ""
        return doppRow(record.level(now), record.pkg, record.app, record.line, record.who, rest, details,
            DoppReminderRules.stamp(record.date, now, UiText.language == "ko"),
            launch?.let { intent -> { runCatching { activity.startActivity(intent) }; Unit } }, actions)
    }

    private fun askTime(id: String, start: Long) {
        val day = java.util.Calendar.getInstance().apply { timeInMillis = start }
        android.app.TimePickerDialog(activity, { _, hour, minute ->
            day.set(java.util.Calendar.HOUR_OF_DAY, hour)
            day.set(java.util.Calendar.MINUTE, minute)
            day.set(java.util.Calendar.SECOND, 0)
            day.set(java.util.Calendar.MILLISECOND, 0)
            DoppReminders.meet(activity, id, day.timeInMillis)
        }, day.get(java.util.Calendar.HOUR_OF_DAY), day.get(java.util.Calendar.MINUTE),
            android.text.format.DateFormat.is24HourFormat(activity)).apply { setTitle(UiText.text("언제 만날까요?")) }.show()
    }

    private fun section(title: String, items: List<DoppReminderItem>, level: (DoppReminderItem) -> Int,
        byEntry: Map<String?, local.androidrelay.companion.product.DoppSortedRecord>) {
        if (items.isEmpty()) return
        list.addView(header(title, false), block(16))
        items.forEach { list.addView(row(it, level(it), byEntry[it.id]), block(8)) }
    }

    private fun row(item: DoppReminderItem, level: Int, record: local.androidrelay.companion.product.DoppSortedRecord?): View {
        val details = ArrayList<String>()
        details += DoppReminderRules.words(item.copy(sender = ""), UiText.language == "ko")
        item.from?.let { details += it }
        val sender = item.sender.takeIf { it != "Dopp" } ?: ""
        val who = record?.who
        val rest = if (who == null || sender != who) sender else ""
        return doppRow(level, item.pkg ?: record?.pkg, item.app, item.title, who, rest, details, null, null, listOf(
            button(UiText.text("되돌리기"), theme.label) { DoppReminders.act(activity, item.id, DoppReminderAction.UNDO) },
            button(UiText.text("완료"), theme.accent) { DoppReminders.act(activity, item.id, DoppReminderAction.DONE) },
        ))
    }

    private fun action(label: String, color: Int, click: () -> Unit) = text(label, 15f, color, true).apply {
        gravity = Gravity.CENTER
        minimumHeight = dp(48)
        setPadding(dp(12), 0, dp(12), 0)
        background = theme.ripple(Color.TRANSPARENT, 12, stroke = null)
        isClickable = true; isFocusable = true
        setOnClickListener { click() }
    }

    private fun button(label: String, color: Int, click: () -> Unit) = text(label, 14f, color, true).apply {
        gravity = Gravity.CENTER
        minimumHeight = dp(36)
        minimumWidth = dp(64)
        setPadding(dp(14), 0, dp(14), 0)
        background = theme.ripple(Color.TRANSPARENT, 18, stroke = palette.line)
        isClickable = true; isFocusable = true
        setOnClickListener { click() }
    }

    private fun note(value: String) = text(value, 14f, theme.secondary).apply {
        setPadding(dp(4), dp(4), dp(4), dp(4))
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }

    private fun exactLine() = LinearLayout(activity).apply {
        gravity = Gravity.CENTER_VERTICAL
        background = theme.rounded(palette.accentSoft, 16)
        setPadding(dp(16), dp(8), dp(8), dp(8))
        addView(text(UiText.text("알림이 몇 분 늦을 수 있어요."), 14f, theme.label), LinearLayout.LayoutParams(0, -2, 1f))
        addView(action(UiText.text("정확한 시각에 알리기"), theme.accent) {
            runCatching {
                activity.startActivity(Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:" + activity.packageName)))
            }
        })
    }

    private fun block(top: Int) = LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(top) }
}
