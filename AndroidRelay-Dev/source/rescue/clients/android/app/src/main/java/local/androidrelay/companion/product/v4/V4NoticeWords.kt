package local.androidrelay.companion.product.v4

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.DoppReminderItem
import local.androidrelay.companion.product.DoppReminderRules
import local.androidrelay.companion.product.DoppSortedRecord

internal object V4NoticeWords {
    fun day(at: Long, korean: Boolean): String =
        SimpleDateFormat(if (korean) "M월 d일 EEEE" else "EEEE, MMMM d", if (korean) Locale.KOREA else Locale.US).format(Date(at))

    fun todayHeading(mine: List<DoppSortedRecord>, today: List<DoppReminderItem>): String? =
        if (mine.isNotEmpty() && today.isNotEmpty()) UiText.text("오늘 할 일") else null

    fun due(item: DoppReminderItem, now: Long, korean: Boolean, twentyFour: Boolean = false): String {
        val clock = if (item.hasTime) DoppReminderRules.clock(item.due, korean, twentyFour) else null
        if (DoppReminderRules.today(item.due, now)) return clock ?: UiText.text("언제든")
        val day = when (DoppReminderRules.dayStart(item.due)) {
            DoppReminderRules.dayEnd(now) -> UiText.text("내일")
            DoppReminderRules.dayStart(now, -1) -> UiText.text("어제")
            else -> DoppReminderRules.date(item.due, korean)
        }
        return listOfNotNull(day, clock?.replace(' ', '\u00a0')).joinToString(if (korean) " " else ", ")
    }

    fun source(item: DoppReminderItem, record: DoppSortedRecord?): List<String> {
        val who = record?.who.orEmpty()
        val sender = item.sender.takeIf { it != "Dopp" && it != item.app && it != who && !who.startsWith("$it (") }.orEmpty()
        return listOf(item.app, who, sender).filter { it.isNotBlank() }.distinct()
    }

    fun name(record: DoppSortedRecord): String = record.who?.takeIf { it.isNotBlank() } ?: record.sender.ifBlank { record.app }

    fun place(record: DoppSortedRecord): List<String> {
        val name = name(record)
        val sender = record.sender.takeIf { it != name && it != record.app && !name.startsWith("$it (") }.orEmpty()
        return listOf(sender, record.app.takeIf { it != name }.orEmpty()).filter { it.isNotBlank() }
    }

    fun detail(record: DoppSortedRecord): String? = record.detail?.takeIf { it.isNotBlank() && it != record.line }
        ?.let { if (record.kind == "spam") UiText.text(it) else it }
}
