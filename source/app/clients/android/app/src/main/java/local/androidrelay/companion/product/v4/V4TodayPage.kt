package local.androidrelay.companion.product.v4

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.DoppAlert
import local.androidrelay.companion.product.DoppLevel
import local.androidrelay.companion.product.DoppReminderBook
import local.androidrelay.companion.product.DoppReminderItem
import local.androidrelay.companion.product.DoppReminderRules
import local.androidrelay.companion.product.DoppReminders
import local.androidrelay.companion.product.DoppSortedGroups
import local.androidrelay.companion.product.DoppSortedRecord
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.relay.DoppPhoneFailure

internal fun DoppReminderBook.atClock(now: Long): List<Any> {
    val byEntry = records.filter { it.entry != null }.associateBy { it.entry }
    return listOf(DoppReminderRules.dayEnd(now), recent.count { it.endedAt != null && now - it.endedAt < DoppReminderRules.RETENTION },
        visible.map { Triple(it.id, it.due < now, DoppLevel.of(it, byEntry[it.id], now)) },
        records.map { listOf(it.id, it.date >= now - 7L * 86_400_000L, (it.due ?: 0) > now, it.forDisplay(now).meetAt, it.level(now)) })
}

internal class V4TodayPage(
    private val activity: Activity,
    private val ui: ProductComponents,
    private val sheets: V4NoticeSheets,
    private val go: (String) -> Unit,
    saved: Bundle?,
) {
    private enum class Tab(val label: String) { TASKS("챙긴 일"), SORTED("모은 알림") }

    private val theme = ui.theme
    private val rows = V4NoticeRows(activity, ui, sheets)
    private var tab = if (saved?.getBoolean("sorted") == true) Tab.SORTED else Tab.TASKS
    private var week = saved?.getBoolean("week") == true
    private var past = saved?.getBoolean("past") == true
    private var ended = saved?.getBoolean("ended") == true
    private val whole = saved?.getStringArrayList("whole").orEmpty().toHashSet()

    fun save(out: Bundle) {
        out.putBoolean("sorted", tab == Tab.SORTED)
        out.putBoolean("week", week)
        out.putBoolean("past", past)
        out.putBoolean("ended", ended)
        out.putStringArrayList("whole", ArrayList(whole))
    }

    fun choose(sorted: Boolean) { tab = if (sorted) Tab.SORTED else Tab.TASKS }

    fun state(): List<Any?> {
        val book = DoppReminders.book(activity)
        val choice = DoppAlert.choice(activity)
        return listOf(book, book.atClock(System.currentTimeMillis()), choice, DoppAlert.blocked(activity) == null,
            DoppReminders.exactAllowed(activity), rows.twentyFour, sheets.leaving)
    }

    fun fill(page: ProductPage) {
        val list = V4Following(activity, ::state) {
            page.beside(V4NoticeWords.day(System.currentTimeMillis(), UiText.language == "ko"))
            draw(it)
        }.apply { byMinute = true }
        sheets.redraw = list::draw
        page.bleed(ui.tabs(Tab.entries.map { UiText.text(it.label) }, tab.ordinal) {
            tab = Tab.entries[it]
            page.scroll.scrollTo(0, 0)
            list.draw()
        })
        page.bleed(list.fillEdge(theme.dp(ProductTheme.GUTTER)))
    }

    fun fillGroup(page: ProductPage, group: String) {
        page.bleed(V4Following(activity, ::state) { list ->
            val now = System.currentTimeMillis()
            val book = DoppReminders.book(activity)
            val records = grouped(book, now).firstOrNull { it.first == group }?.second.orEmpty()
            if (records.isEmpty()) list.addView(ui.empty(V4NoticeWords.todayHint(book, sorted = true) ?: UiText.text("알림이 오면 여기에 종류별로 모여요.")))
            else list.addView(notices(records, now).apply { showDividers = LinearLayout.SHOW_DIVIDER_MIDDLE })
        }.apply { byMinute = true }.fillEdge(theme.dp(ProductTheme.GUTTER)))
    }

    private fun draw(list: LinearLayout) {
        val book = DoppReminders.book(activity)
        val now = System.currentTimeMillis()
        V4NoticeWords.todayHint(book, sorted = tab == Tab.SORTED)?.let {
            list.addView(words(it))
            return
        }
        if (book.queue.isNotEmpty()) list.addView(words(UiText.text("Mac에 연결되면 반영돼요.")))
        if (tab == Tab.SORTED) sorted(list, book, now) else tasks(list, book, now)
    }

    private fun tasks(list: LinearLayout, book: DoppReminderBook, now: Long) {
        val hints = hints()
        if (hints.isNotEmpty()) list.addView(ui.panel(*hints.toTypedArray()), LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(16) })
        val records = book.records
        val byEntry = records.filter { it.entry != null }.associateBy { it.entry }
        val level = { item: DoppReminderItem -> DoppLevel.of(item, byEntry[item.id], now) }
        val leaving = sheets.leaving
        val shown = DoppLevel.order(book.visible.filter { it.id !in leaving }, now, level, { it.due },
            { byEntry[it.id]?.effectiveWeight ?: it.weight ?: 0 }, { it.date ?: it.due })
        fun lines(items: List<DoppReminderItem>) = ui.lines(*items.map { rows.thing(it, level(it), byEntry[it.id], book, now) }.toTypedArray())
        val (missed, kept) = shown.partition { it.id in book.missed }
        if (missed.isNotEmpty()) {
            list.addView(caption(UiText.text("놓친 미리 알림")))
            list.addView(lines(missed))
        }
        val mine = DoppSortedGroups.findsMeToday(records, book.visible, now, DoppReminderRules.dayStart(now)).filter { it.id !in leaving }
        if (mine.isNotEmpty()) {
            list.addView(caption(UiText.text("나를 찾는 알림") + " " + mine.size))
            list.addView(ui.lines(*mine.map { rows.notice(it, now, waiting = true) }.toTypedArray()))
        }
        val recent = book.recoverable(now)
        if (shown.isEmpty() && mine.isEmpty() && recent.isEmpty()) {
            list.addView(words(UiText.text("Mac의 Dopp이 챙긴 일이 여기에 보여요.")))
            return
        }
        val (today, other) = kept.partition { !it.restoredPast && DoppReminderRules.today(it.due, now) }
        val (old, later) = other.partition { it.due <= now }
        val first = today.firstOrNull()
        val heading = V4NoticeWords.todayHeading(mine, today)
        if (first != null) {
            if (heading != null) list.addView(caption(heading))
            list.addView(rows.first(first, byEntry[first.id], book, now, headed = heading != null))
            if (today.size > 1) list.addView(lines(today.drop(1)))
        } else if (missed.isEmpty() && mine.isEmpty()) list.addView(ui.heading(UiText.text("오늘 할 일을 다 했어요")).apply {
            setPadding(theme.dp(8), theme.dp(30), theme.dp(8), theme.dp(10))
        })
        if (later.isNotEmpty()) {
            list.addView(caption(UiText.text("다가오는 일")))
            list.addView(lines(later))
        }
        if (old.isNotEmpty()) {
            list.addView(ui.space(14))
            list.addView(ui.lines(ui.foldRow(UiText.format("지난 일 {0}개", old.size), past) {
                past = !past
                (list as V4Following).draw()
            }))
            if (past) list.addView(lines(old))
        }
        if (recent.isNotEmpty()) {
            list.addView(ui.space(16))
            list.addView(ui.lines(ui.foldRow(UiText.format("지우거나 끝낸 일 {0}개", recent.size), ended) {
                ended = !ended
                (list as V4Following).draw()
            }))
            if (ended) list.addView(lines(recent))
        }
    }

    private fun hints(): List<View> = listOfNotNull(
        DoppAlert.blocked(activity)?.let { hint("폰 알림이 꺼져 있어서 미리 알림이 울리지 않아요.", it) },
        if (DoppReminders.exactAllowed(activity)) null else hint("미리 알림이 몇 분 늦을 수 있어요.",
            Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM, Uri.parse("package:" + activity.packageName))),
        if (DoppAlert.choice(activity).dndAsked) null else ui.messageRow(UiText.text("방해 금지 중에도 Dopp 알림을 울릴까요?"), UiText.text("고르기")) { sheets.askDnd() },
    )

    private fun hint(line: String, settings: Intent) = ui.messageRow(UiText.text(line), UiText.text("설정 열기")) {
        DoppPhoneFailure.ACTION.attempt { activity.startActivity(settings) }
    }

    private fun grouped(book: DoppReminderBook, now: Long) = DoppSortedGroups.grouped(book.records,
        if (week) now - 7L * 86_400_000L else DoppReminderRules.dayStart(now), now)

    private fun sorted(list: LinearLayout, book: DoppReminderBook, now: Long) {
        list.addView(ui.segments(listOf(UiText.text("오늘"), UiText.text("지난 7일")), if (week) 1 else 0) {
            week = it == 1
            (list as V4Following).draw()
        }, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(16) })
        val groups = grouped(book, now)
        if (groups.isEmpty()) {
            list.addView(words(UiText.text("알림이 오면 여기에 종류별로 모여요.")))
            return
        }
        val (folded, open) = groups.partition { it.first in DoppSortedGroups.folded }
        for ((group, records) in open) {
            list.addView(caption(UiText.text(DoppSortedGroups.title(group)) + " " + records.size))
            val shown = if (group in whole) records else records.take(DoppSortedGroups.SHOWN)
            list.addView(notices(shown, now))
            if (records.size > shown.size) list.addView(ui.link(UiText.text("모두 보기")) {
                whole += group
                (list as V4Following).draw()
            }, LinearLayout.LayoutParams(-2, -2))
        }
        if (folded.isEmpty()) return
        list.addView(ui.space(28))
        list.addView(ui.panel(*folded.map { (group, records) ->
            ui.row(UiText.text(DoppSortedGroups.title(group)), value = UiText.format("{0}개", records.size), action = { go(V4Destinations.group(group)) })
        }.toTypedArray()))
    }

    private fun notices(records: List<DoppSortedRecord>, now: Long) = ui.lines(*records.map { rows.notice(it, now) }.toTypedArray())

    private fun caption(value: String) = ui.sectionCaption(value).apply { setPadding(theme.dp(8), theme.dp(24), theme.dp(8), theme.dp(12)) }

    private fun words(value: String) = ui.empty(value).apply {
        setPadding(theme.dp(8), theme.dp(18), theme.dp(8), theme.dp(6))
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
}
