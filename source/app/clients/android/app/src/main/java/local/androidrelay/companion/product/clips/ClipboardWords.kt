package local.androidrelay.companion.product.clips

import android.content.Context
import android.text.format.DateFormat
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.ClipboardHistoryRow
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.MacControlReply
import local.androidrelay.companion.product.send.PhotoLine
import local.androidrelay.companion.product.send.SendWords
import java.time.LocalDate
import java.time.ZoneId
import java.util.Date

internal class ClipboardGroup(val title: String, val rows: List<ClipboardHistoryRow>)

internal object ClipboardWords {
    enum class Filter { ALL, PINNED, IMAGES }

    fun empty(filter: Filter) = UiText.text(if (filter == Filter.ALL) "복사한 것이 아직 없어요" else "이 종류의 기록이 없어요")

    fun groups(rows: List<ClipboardHistoryRow>, filter: Filter, today: LocalDate, day: (LocalDate) -> String,
        zone: ZoneId = ZoneId.systemDefault()): List<ClipboardGroup> {
        val shown = if (filter == Filter.IMAGES) rows.filter { it.image } else rows
        val pinned = shown.filter { it.pinned }.sortedByDescending { it.at }
        val rest = if (filter == Filter.PINNED) emptyList() else shown.filterNot { it.pinned }.sortedByDescending { it.at }
        return (listOf(ClipboardGroup(UiText.text("고정", "list"), pinned)) +
            rest.groupBy { PhotoLine.dayOf(it.at, zone).coerceAtMost(today) }.map { (date, items) -> ClipboardGroup(day(date), items) })
            .filter { it.rows.isNotEmpty() }
    }

    fun current(rows: List<ClipboardHistoryRow>, text: String?, onPhone: String?,
        copiedImage: Pair<String, String>? = null, imageID: String? = null): ClipboardHistoryRow? {
        if (text == null) {
            val id = copiedImage?.takeIf { it.second == imageID }?.first ?: return null
            return rows.firstOrNull { it.image && it.id == id }
        }
        val size = text.toByteArray().size
        val matches = rows.filter { !it.image && it.size == size && it.text == text }
        return matches.singleOrNull() ?: matches.firstOrNull { it.id == onPhone }
    }

    fun time(context: Context, at: Long): String = DateFormat.getTimeFormat(context).format(Date(at))

    fun moment(context: Context, at: Long): String =
        if (PhotoLine.dayOf(at, ZoneId.systemDefault()) >= LocalDate.now()) time(context, at) else SendWords.moment(context, at)

    fun listed(context: Context, row: ClipboardHistoryRow): String = if (row.pinned) moment(context, row.at) else time(context, row.at)

    fun origin(row: ClipboardHistoryRow) = UiText.text(if (row.fromPhone) "폰" else "Mac")

    fun copied(fromPhone: Boolean, moment: String) = UiText.format(if (fromPhone) "폰에서 복사, {0}" else "Mac에서 복사, {0}", moment)

    fun failure(reply: MacControlReply?, otherwise: String, toMac: Boolean = false): String = UiText.text(when {
        reply == null -> "Mac이 응답하지 않아요"
        reply.error == MacControlRemoteError.STALE -> "Mac에서 이미 삭제했어요"
        reply.error == MacControlRemoteError.SHARING_OFF -> if (toMac) "폰에서 Mac으로 클립보드 공유가 꺼져 있어요" else "Mac에서 폰으로 클립보드 공유가 꺼져 있어요"
        reply.error == MacControlRemoteError.CLIPBOARD_SENDING -> "Mac에서 이미지를 받는 중이에요"
        else -> otherwise
    })
}
