package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.content.pm.LauncherApps
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.UserManager
import android.text.InputType
import android.view.View
import android.widget.LinearLayout
import java.util.Calendar
import local.androidrelay.companion.UiText
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.product.DoppAlert
import local.androidrelay.companion.product.DoppPhoneApp
import local.androidrelay.companion.product.DoppPreviousTime
import local.androidrelay.companion.product.DoppReminderAction
import local.androidrelay.companion.product.DoppReminderItem
import local.androidrelay.companion.product.DoppReminderRules
import local.androidrelay.companion.product.DoppReminders
import local.androidrelay.companion.product.DoppSortedGroups
import local.androidrelay.companion.product.DoppSortedRecord
import local.androidrelay.companion.product.ProductChoice
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductDialogAction
import local.androidrelay.companion.product.ProductMark
import local.androidrelay.companion.product.ProductRow
import local.androidrelay.companion.relay.DoppPhoneFailure

internal fun noticeLaunch(id: String?, app: DoppPhoneApp?, personal: () -> (() -> Unit)?, other: (String) -> Unit): (() -> Unit)? {
    val profile = if (app != null) app.lookupProfile else id?.substringAfter('/', "")?.takeIf { it.isNotEmpty() }
    return if (profile == null) personal() else ({ other(profile) })
}

internal class V4NoticeSheets(private val activity: Activity, private val ui: ProductComponents, private val go: (String) -> Unit) {
    private val theme = ui.theme
    private var sheet: Dialog? = null
    private data class Picking(val id: String, val day: Calendar?, val key: String = "pickEntry")
    private var picking: Picking? = null
    private var over: Dialog? = null
        set(value) { field = value; picking = null }
    private var shown: Pair<String, String>? = null
    private val waits = Handler(Looper.getMainLooper())
    private val going = hashSetOf<String>()
    val leaving: Set<String> get() = going.toSet()
    var redraw: () -> Unit = {}
    private val korean get() = UiText.language == "ko"
    private val twentyFour get() = android.text.format.DateFormat.is24HourFormat(activity)

    fun save(out: Bundle) {
        shown?.let { (kind, id) -> out.putString(kind, id) }
        if (over?.isShowing == true) picking?.let { (id, day, key) ->
            out.putString(key, id)
            if (day != null) out.putLong("pickAt", day.timeInMillis)
        }
    }

    fun restore(saved: Bundle) {
        saved.getString(THING)?.let { id ->
            thing(id, if (saved.getString("pickSchedule") == id) saved.getLong("pickAt") else null)
        }
        saved.getString(NOTICE)?.let(::notice)
        saved.getString("pickEntry")?.let { pickTime(it, saved.getLong("pickAt")) }
        saved.getString("pickMeeting")?.let { askTime(it, saved.getLong("pickAt")) }
    }

    fun dismiss() {
        over?.dismiss()
        sheet?.dismiss()
    }

    fun arrive() {
        dismiss()
        DoppReminders.openTravel?.let { id ->
            DoppReminders.openTravel = null
            DoppReminders.book(activity).active.firstOrNull { it.id == id }?.let { travel(it) }
        }
        DoppReminders.openPick?.let { entry ->
            DoppReminders.openPick = null
            pickTime(entry)
        }
    }

    fun openApp(id: String) {
        dismiss()
        go(V4Destinations.app(id))
    }

    fun done(id: String) = leave(id, "완료로 표시했어요") { DoppReminders.act(activity, id, DoppReminderAction.DONE) }

    fun delete(id: String) = leave(id, "삭제했어요") { DoppReminders.act(activity, id, DoppReminderAction.UNDO) }

    fun read(id: String) = leave(id, "읽음으로 표시했어요") { DoppReminders.see(activity, id) }

    private fun leave(id: String, said: String, run: () -> DoppPhoneFailure?) {
        going += id
        redraw()
        ui.undoToast(UiText.text(said), gone = { if (going.remove(id)) settle(run()) }) {
            going -= id
            redraw()
        }
    }

    private fun settle(failure: DoppPhoneFailure?) {
        waits.post {
            if (activity.isDestroyed) return@post
            redraw()
            result(failure)
        }
    }

    fun result(failure: DoppPhoneFailure?) {
        if (failure != null) ui.toast(UiText.text("처리하지 못했어요. 다시 시도해 주세요.") + " (" + failure.code + ")")
    }

    fun thing(id: String, resume: Long? = null) {
        val book = DoppReminders.book(activity)
        var item = book.active.firstOrNull { it.id == id } ?: run {
            val now = System.currentTimeMillis()
            val ended = book.recoverable(now).firstOrNull { it.id == id } ?: return
            val stamp = V4NoticeWords.due(ended.copy(due = ended.endedAt ?: return, hasTime = true, dueDay = null), now, korean, twentyFour)
            val line = if (ended.completed) UiText.format("{0}에 끝냄", stamp) else UiText.format("{0}에 지움", stamp)
            present(THING to id, ended.title, line, listOf(ui.body(V4NoticeWords.due(ended, now, korean, twentyFour))),
                ui.sheetRows(), listOf(ProductDialogAction(UiText.text("되살리기"), ProductDialogAction.Role.PRIMARY) {
                    result(DoppReminders.restore(activity, id))
                }))
            return
        }
        val record = book.records.firstOrNull { it.entry == id }
        DoppReminders.look(activity, id)
        val rows = ui.sheetRows()
        val editable = DoppReminderRules.SCHEDULE in book.features
        var timeRow: ProductRow? = null
        var advanceRow: ProductRow? = null
        var previousRow: ProductRow? = null
        var travelRow: ProductRow? = null
        fun show() {
            val now = System.currentTimeMillis()
            timeRow?.showValue(V4NoticeWords.due(item, now, korean, twentyFour))
            advanceRow?.showValue(V4NoticeWords.reminders(item, korean, twentyFour))
            previousRow?.visibility = if (item.earlier(now).isEmpty()) View.GONE else View.VISIBLE
            travelRow?.apply {
                visibility = if (item.leaves && item.due > now) View.VISIBLE else View.GONE
                showValue(travelWords(item.travel))
            }
        }
        fun refresh() {
            item = DoppReminders.book(activity).active.firstOrNull { it.id == id } ?: return
            show()
        }
        fun save(at: Long? = null, advance: Int? = null, prior: DoppPreviousTime? = null) {
            val failure = DoppReminders.schedule(activity, id, at, advance, prior)
            if (failure == null) refresh() else result(failure)
        }
        if (editable) {
            timeRow = ui.row(UiText.text("시각 바꾸기"), mark = ProductMark.CHOOSE, action = {
                changeTime(item) { save(at = it) }
            }).also(rows::addView)
            advanceRow = ui.row(UiText.text("미리 알림"), mark = ProductMark.CHOOSE, action = {
                minutes(UiText.text("미리 알림"), item.advance, V4Travel.advances, V4NoticeWords::advance) { save(advance = it) }
            }).also(rows::addView)
        }
        if (DoppReminderRules.TRAVEL in book.features) {
            travelRow = ui.row(UiText.text("가는 데 걸리는 시간"), mark = ProductMark.CHOOSE, action = {
                travel(item, ::refresh)
            }).also(rows::addView)
        }
        if (editable && DoppReminderRules.HISTORY in book.features) {
            val title = UiText.text("이전 시각")
            previousRow = ui.row(title, mark = ProductMark.CHOOSE, action = {
                val now = System.currentTimeMillis()
                val times = item.earlier(now)
                val labels = times.map { old ->
                    V4NoticeWords.due(item.copy(due = old.due, hasTime = old.hasTime, dueDay = old.dueDay), now, korean, twentyFour)
                }
                if (times.isNotEmpty()) over = ui.choices(title, labels) { index -> save(at = times[index].due, prior = times[index]) }
            }).also(rows::addView)
        }
        show()
        appRows(item.pkg ?: record?.pkg, item.app, item.appID ?: record?.appID).forEach(rows::addView)
        val source = V4NoticeWords.source(item, record)
        val from = item.from?.takeIf { it.isNotBlank() }
        val whenDue = if (editable) emptyList() else listOf(DoppReminderRules.words(item.copy(sender = ""), korean, twentyFour))
        present(THING to id, item.title, (whenDue + if (from == null) source else emptyList()).joinToString(", ").ifEmpty { null },
            from?.let { listOf(ui.caption(source.joinToString(", ")), ui.body(it)) }, rows, listOf(
                ProductDialogAction(UiText.text("삭제"), ProductDialogAction.Role.DANGER) { delete(id) },
                ProductDialogAction(UiText.text("완료로 표시"), ProductDialogAction.Role.PRIMARY) { done(id) },
            ))
        if (editable && resume != null) changeTime(item, resume) { save(at = it) }
    }

    fun notice(id: String) {
        val record = DoppReminders.book(activity).records.firstOrNull { it.id == id }?.forDisplay(System.currentTimeMillis()) ?: return
        val rows = ui.sheetRows()
        reminder(record)?.let { add -> rows.addView(ui.row(UiText.text("미리 알림 추가"), mark = ProductMark.NONE, action = { sheet?.dismiss(); add() })) }
        if (record.waitsForMe) rows.addView(ui.row(UiText.text("읽음으로 표시"), mark = ProductMark.NONE, action = {
            sheet?.dismiss()
            read(id)
        }))
        appRows(record.pkg.takeIf { record.kind != "spam" }, record.app, record.appID).forEach(rows::addView)
        val place = V4NoticeWords.place(record) + DoppReminderRules.stamp(record.date, System.currentTimeMillis(), korean, twentyFour)
        val words = listOfNotNull(ui.body(record.line), V4NoticeWords.detail(record)?.let(ui::line),
            DoppSortedGroups.did(record.did)?.let { ui.caption(UiText.text(it)) })
        present(NOTICE to id, V4NoticeWords.name(record), place.joinToString(", "), words, rows, listOf(ProductDialogAction(UiText.text("닫기"))))
    }

    private fun appRows(pkg: String?, name: String, appID: String?): List<View> {
        val app = DoppReminders.book(activity).apps?.firstOrNull { it.id == appID }
        val open = pkg?.let { name ->
            noticeLaunch(appID, app, {
                activity.packageManager.getLaunchIntentForPackage(name)?.let { intent -> { activity.startActivity(intent) } }
            }) { profile ->
                val user = RelayNotificationListenerService.iconOrigin(name, profile)?.user
                    ?: profile.removePrefix("serial:").toLongOrNull()?.let { activity.getSystemService(UserManager::class.java).getUserForSerialNumber(it) }
                    ?: error("unavailable")
                val launcher = activity.getSystemService(LauncherApps::class.java)
                val target = launcher.getActivityList(name, user).first().componentName
                launcher.startMainActivity(target, user, null, null)
            }
        }
        return listOfNotNull(
            open?.let { launch ->
                ui.row(UiText.format("{0} 앱 열기", name), mark = ProductMark.OUTSIDE, action = {
                    if (DoppPhoneFailure.ACTION.attempt(launch).isFailure) result(DoppPhoneFailure.ACTION)
                })
            },
            app?.let { ui.row(UiText.format("{0} 알림 규칙", it.name), action = { openApp(it.id) }) },
        )
    }

    private fun present(key: Pair<String, String>, title: String, line: String?, words: List<View>?, rows: LinearLayout, actions: List<ProductDialogAction>) {
        val side = theme.dp(24)
        val content = ui.column().apply {
            layoutParams = LinearLayout.LayoutParams(-1, -2).apply { marginStart = -side; marginEnd = -side }
            if (words != null) addView(ui.box().apply {
                words.forEachIndexed { index, view -> addView(view, LinearLayout.LayoutParams(-1, -2).apply { if (index > 0) topMargin = theme.dp(6) }) }
            }, LinearLayout.LayoutParams(-1, -2).apply { marginStart = side; marginEnd = side; bottomMargin = theme.dp(6) })
            addView(rows, LinearLayout.LayoutParams(-1, -2))
        }
        sheet?.dismiss()
        shown = key
        sheet = ui.sheet(title, line, content, actions, onDismiss = { if (shown == key) shown = null })
    }

    fun reminder(record: DoppSortedRecord): (() -> Unit)? = when {
        record.meetAt != null -> ({ askTime(record.id, record.meetAt) })
        record.canRemind(System.currentTimeMillis()) && record.entry != null -> ({ result(DoppReminders.act(activity, record.entry, DoppReminderAction.REMIND)) })
        record.takesTime && record.entry != null -> ({ pickTime(record.entry) })
        else -> null
    }

    private fun travelWords(minutes: Int?) = if (minutes == null || minutes == 0) UiText.text("안 정함") else DoppReminderRules.travelWords(minutes)

    private fun travel(item: DoppReminderItem, chosen: () -> Unit = {}) {
        val current = item.travel ?: 0
        minutes(UiText.text("가는 데 걸리는 시간"), current, V4Travel.minutes(current, DoppAlert.lastTravel(activity)), ::travelWords) { value ->
            val failure = DoppReminders.travel(activity, item.id, value)
            if (failure == null) chosen() else result(failure)
        }
    }

    private fun minutes(title: String, current: Int?, values: List<Int>, words: (Int) -> String, pick: (Int) -> Unit) {
        val selected = if (current == null) -1 else if (current in values) values.indexOf(current) else values.size
        over = ui.choices(title, values.map { ProductChoice(words(it)) } + ProductChoice(UiText.text("직접 입력")), selected) { index ->
            if (index < values.size) pick(values[index]) else {
                val field = ui.field(UiText.text("분")).apply {
                    inputType = InputType.TYPE_CLASS_NUMBER
                    if (current != null && current > 0) setText(current.toString())
                    setSelection(text.length)
                }
                over = ui.edit(title, field, UiText.text("분으로 적어 주세요"), validate = V4Travel::problem) { pick(it.trim().toInt()); true }
            }
        }
    }

    private fun changeTime(item: DoppReminderItem, resume: Long = 0, save: (Long) -> Unit) {
        val title = UiText.text("시각 바꾸기")
        val day = Calendar.getInstance()
        val today = DoppReminderRules.dayStart(day.timeInMillis)
        fun clock() {
            chooseTime(title, day, UiText.text("저장"), save)
            picking = Picking(item.id, day, "pickSchedule")
        }
        if (resume != 0L) {
            day.timeInMillis = resume
            clock()
        } else {
            val start = maxOf(today, item.displayDue)
            if (item.hasTime) day.timeInMillis = item.due
            val date = Calendar.getInstance().apply { timeInMillis = start }
            over = ui.date(title, date, earliest = today) { year, month, selected ->
                day.set(year, month, selected)
                clock()
            }
            picking = Picking(item.id, null, "pickSchedule")
        }
    }

    private fun pickTime(entry: String, at: Long = 0) {
        val day = Calendar.getInstance()
        val today = DoppReminderRules.dayStart(day.timeInMillis)
        val title = UiText.text("언제 알릴까요?")
        if (at >= today) {
            day.timeInMillis = at
            chooseTime(title, day) { result(DoppReminders.remindAt(activity, entry, it)) }
            picking = Picking(entry, day)
        } else {
            day.add(Calendar.HOUR_OF_DAY, 1)
            over = ui.date(title, day, earliest = today) { year, month, date ->
                day.set(year, month, date)
                pickTime(entry, day.timeInMillis)
            }
            picking = Picking(entry, null)
        }
    }

    private fun askTime(id: String, start: Long) {
        val day = Calendar.getInstance().apply { timeInMillis = start }
        chooseTime(UiText.text("만날 시각"), day) { result(DoppReminders.meet(activity, id, it)) }
        picking = Picking(id, day, "pickMeeting")
    }

    private fun chooseTime(title: String, day: Calendar, effect: String = UiText.text("추가"), save: (Long) -> Unit) {
        fun at(hour: Int, minute: Int) = (day.clone() as Calendar).run {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            timeInMillis
        }
        over = ui.time(title, day, effect, moved = { hour, minute -> day.timeInMillis = at(hour, minute) },
            problem = { hour, minute -> V4Travel.past(at(hour, minute), System.currentTimeMillis()) }) { hour, minute ->
            save(at(hour, minute))
        }
    }

    fun askDnd() {
        val answers = listOf("vibrate" to "진동으로", "sound" to "소리로", "quiet" to "조용히 두기")
        over = ui.choices(UiText.text("방해 금지 중에도 Dopp 알림을 울릴까요?"), answers.map { UiText.text(it.second) }) {
            DoppAlert.answer(activity, answers[it].first)
        }
    }

    private companion object {
        const val THING = "thing"
        const val NOTICE = "notice"
    }
}

internal object V4Travel {
    val advances = listOf(0, 10, 30, 60, 1440)
    private val usual = listOf(0, 10, 20, 30, 45, 60, 90)

    fun minutes(current: Int, last: Int): List<Int> = (usual + current + last).distinct().sorted()

    fun problem(typed: String): String? =
        if (typed.trim().toIntOrNull() in 1..1440) null else UiText.text("1분에서 1440분 사이로 적어 주세요")

    fun past(at: Long, now: Long): String? = if (at > now) null else UiText.text("이미 지난 시각이에요")
}
