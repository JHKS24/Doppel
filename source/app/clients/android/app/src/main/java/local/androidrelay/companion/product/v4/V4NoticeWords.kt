package local.androidrelay.companion.product.v4

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.DoppReminderBook
import local.androidrelay.companion.product.DoppReminderItem
import local.androidrelay.companion.product.DoppReminderRules
import local.androidrelay.companion.product.DoppRing
import local.androidrelay.companion.product.DoppSortedRecord

internal object V4NoticeWords {
    fun automaticHint(): String = UiText.text("자동으로 챙기려면 macOS 26 이상에서 Apple Intelligence를 쓸 수 있어야 해요. Mac에서 ‘알림 알아서 챙기기’와 ‘폰에서도 알리기’를 켜면 여기에 보여요.")

    fun todayHint(book: DoppReminderBook, sorted: Boolean): String? =
        if (!book.enabled || (sorted && !book.automatic)) automaticHint() else null

    fun appListHint(book: DoppReminderBook): String? = when {
        book.apps == null && book.revision == 0L -> UiText.text("Mac과 연결되면 쓸 수 있어요")
        book.apps == null -> UiText.text("여기서 앱을 고르려면 Mac 앱을 업데이트해 주세요.")
        !book.automatic -> automaticHint()
        book.apps.isEmpty() -> UiText.text("알림을 보낸 앱이 여기에 보여요.")
        else -> null
    }

    fun day(at: Long, korean: Boolean): String =
        SimpleDateFormat(if (korean) "M월 d일 EEEE" else "EEEE, MMMM d", if (korean) Locale.KOREA else Locale.US).format(Date(at))

    fun todayHeading(mine: List<DoppSortedRecord>, today: List<DoppReminderItem>): String? =
        if (mine.isNotEmpty() && today.isNotEmpty()) UiText.text("오늘 할 일") else null

    fun due(item: DoppReminderItem, now: Long, korean: Boolean, twentyFour: Boolean = false): String {
        val clock = if (item.hasTime) DoppReminderRules.clock(item.due, korean, twentyFour) else null
        val due = item.displayDue
        if (DoppReminderRules.today(due, now)) return clock ?: UiText.text("언제든")
        val day = when (DoppReminderRules.dayStart(due)) {
            DoppReminderRules.dayEnd(now) -> UiText.text("내일")
            DoppReminderRules.dayStart(now, -1) -> UiText.text("어제")
            else -> DoppReminderRules.date(due, korean)
        }
        return listOfNotNull(day, clock?.replace(' ', '\u00a0')).joinToString(if (korean) " " else ", ")
    }

    fun advance(minutes: Int): String = when (minutes) {
        0 -> UiText.text("제시간에만")
        10 -> UiText.text("10분 전")
        30 -> UiText.text("30분 전")
        60 -> UiText.text("1시간 전")
        1440 -> UiText.text("하루 전")
        else -> UiText.format("{0} 전", DoppReminderRules.travelWords(minutes))
    }

    fun reminders(item: DoppReminderItem, korean: Boolean, twentyFour: Boolean): String {
        item.advance?.let { return advance(it) }
        val rings = item.ringList.filterNot { it.kind == DoppRing.LEAVE || it.kind == DoppRing.LEAVE_SOON }
        return rings.joinToString(", ") { ring ->
            val minutes = (item.due - ring.at) / 60_000L
            when {
                !item.hasTime || minutes !in 0L..1440L -> DoppReminderRules.words(
                    item.copy(due = ring.at, hasTime = true, sender = ""), korean, twentyFour)
                minutes == 0L && rings.size > 1 -> UiText.text("정각")
                else -> advance(minutes.toInt())
            }
        }.ifEmpty { UiText.text("안 정함") }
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
