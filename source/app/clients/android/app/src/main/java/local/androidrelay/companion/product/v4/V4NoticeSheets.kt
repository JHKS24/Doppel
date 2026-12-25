package local.androidrelay.companion.product.v4

import android.app.Activity
import android.app.Dialog
import android.content.pm.LauncherApps
import android.os.Bundle
import android.os.UserManager
import android.text.InputType
import android.view.View
import android.widget.LinearLayout
import java.util.Calendar
import local.androidrelay.companion.UiText
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.product.DoppAlert
import local.androidrelay.companion.product.DoppPhoneApp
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
    private var picking: Pair<String, Calendar?>? = null
    private var over: Dialog? = null
        set(value) { field = value; picking = null }
    private var shown: Pair<String, String>? = null
    private val korean get() = UiText.language == "ko"
    private val twentyFour get() = android.text.format.DateFormat.is24HourFormat(activity)

    fun save(out: Bundle) {
        shown?.let { (kind, id) -> out.putString(kind, id) }
        if (over?.isShowing == true) picking?.let { (entry, day) ->
            out.putString("pickEntry", entry)
            if (day != null) out.putLong("pickAt", day.timeInMillis)
        }
    }

    fun restore(saved: Bundle) {
        saved.getString(THING)?.let(::thing)
        saved.getString(NOTICE)?.let(::notice)
        saved.getString("pickEntry")?.let { pickTime(it, saved.getLong("pickAt")) }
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

    fun result(failure: DoppPhoneFailure?) {
        if (failure != null) ui.toast(UiText.text("처리하지 못했어요. 다시 시도해 주세요.") + " (" + failure.code + ")")
    }

    fun thing(id: String) {
        val book = DoppReminders.book(activity)
        val item = book.active.firstOrNull { it.id == id } ?: return
        val record = book.records.firstOrNull { it.entry == id }
        DoppReminders.look(activity, id)
        val rows = ui.sheetRows()
        if (DoppReminderRules.TRAVEL in book.features && item.leaves && item.due > System.currentTimeMillis()) {
            lateinit var row: ProductRow
            row = ui.row(UiText.text("가는 데 걸리는 시간"), mark = ProductMark.CHOOSE, value = travelWords(book.travelPending(id) ?: item.travel),
                action = { travel(item) { row.showValue(travelWords(it)) } })
            rows.addView(row)
        }
        appRows(item.pkg ?: record?.pkg, item.app, item.appID ?: record?.appID).forEach(rows::addView)
        val source = V4NoticeWords.source(item, record)
        val from = item.from?.takeIf { it.isNotBlank() }
        present(THING to id, item.title,
            (listOf(DoppReminderRules.words(item.copy(sender = ""), korean, twentyFour)) + if (from == null) source else emptyList()).joinToString(", "),
            from?.let { listOf(ui.caption(source.joinToString(", ")), ui.body(it)) }, rows, listOf(
                ProductDialogAction(UiText.text("삭제"), ProductDialogAction.Role.DANGER) { result(DoppReminders.act(activity, id, DoppReminderAction.UNDO)) },
                ProductDialogAction(UiText.text("완료로 표시"), ProductDialogAction.Role.PRIMARY) { result(DoppReminders.act(activity, id, DoppReminderAction.DONE)) },
            ))
    }

    fun notice(id: String) {
        val record = DoppReminders.book(activity).records.firstOrNull { it.id == id } ?: return
        val rows = ui.sheetRows()
        reminder(record)?.let { add -> rows.addView(ui.row(UiText.text("미리 알림 추가"), mark = ProductMark.NONE, action = { sheet?.dismiss(); add() })) }
        if (record.waitsForMe) rows.addView(ui.row(UiText.text("읽음으로 표시"), mark = ProductMark.NONE, action = {
            sheet?.dismiss()
            result(DoppReminders.see(activity, id))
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

    private fun present(key: Pair<String, String>, title: String, line: String, words: List<View>?, rows: LinearLayout, actions: List<ProductDialogAction>) {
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
        record.meetAt != null && record.meetAt >= DoppReminderRules.dayStart(System.currentTimeMillis()) -> ({ askTime(record.id, record.meetAt) })
        record.ask && record.entry != null -> ({ result(DoppReminders.act(activity, record.entry, DoppReminderAction.REMIND)) })
        record.takesTime && record.entry != null -> ({ pickTime(record.entry) })
        else -> null
    }

    private fun travelWords(minutes: Int?) = if (minutes == null || minutes == 0) UiText.text("안 정함") else DoppReminderRules.travelWords(minutes)

    private fun travel(item: DoppReminderItem, chosen: (Int) -> Unit = {}) {
        val current = DoppReminders.book(activity).travelPending(item.id) ?: item.travel ?: 0
        val minutes = V4Travel.minutes(current, DoppAlert.lastTravel(activity))
        fun pick(value: Int) {
            val failure = DoppReminders.travel(activity, item.id, value)
            if (failure == null) chosen(value)
            result(failure)
        }
        over = ui.choices(UiText.text("가는 데 걸리는 시간"),
            minutes.map { ProductChoice(travelWords(it)) } + ProductChoice(UiText.text("직접 입력")), minutes.indexOf(current)) { index ->
            if (index < minutes.size) pick(minutes[index]) else {
                val field = ui.field(UiText.text("분")).apply {
                    inputType = InputType.TYPE_CLASS_NUMBER
                    if (current > 0) setText(current.toString())
                    setSelection(text.length)
                }
                over = ui.edit(UiText.text("가는 데 걸리는 시간"), field, UiText.text("분으로 적어 주세요"), validate = V4Travel::problem) { pick(it.toInt()); true }
            }
        }
    }

    private fun pickTime(entry: String, at: Long = 0) {
        val day = Calendar.getInstance()
        val today = DoppReminderRules.dayStart(day.timeInMillis)
        val title = UiText.text("언제 알릴까요?")
        if (at >= today) {
            day.timeInMillis = at
            chooseTime(title, day) { result(DoppReminders.remindAt(activity, entry, it)) }
            picking = entry to day
        } else {
            day.add(Calendar.HOUR_OF_DAY, 1)
            over = ui.date(title, day, earliest = today) { year, month, date ->
                day.set(year, month, date)
                pickTime(entry, day.timeInMillis)
            }
            picking = entry to null
        }
    }

    private fun askTime(id: String, start: Long) = chooseTime(UiText.text("만날 시각"), Calendar.getInstance().apply { timeInMillis = start }) {
        result(DoppReminders.meet(activity, id, it))
    }

    private fun chooseTime(title: String, day: Calendar, save: (Long) -> Unit) {
        fun at(hour: Int, minute: Int) = (day.clone() as Calendar).run {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            timeInMillis
        }
        over = ui.time(title, day, UiText.text("추가"), moved = { hour, minute -> day.timeInMillis = at(hour, minute) },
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
    private val usual = listOf(0, 10, 20, 30, 45, 60, 90)

    fun minutes(current: Int, last: Int): List<Int> = (usual + current + last).distinct().sorted()

    fun problem(typed: String): String? =
        if (typed.trim().toIntOrNull() in 1..1440) null else UiText.text("1분에서 1440분 사이로 적어 주세요")

    fun past(at: Long, now: Long): String? = if (at > now) null else UiText.text("이미 지난 시각이에요")
}
