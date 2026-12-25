package local.androidrelay.companion.product.send

import android.content.Context
import local.androidrelay.companion.UiText
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Date
import java.util.Locale

internal object SendWords {
    fun day(day: LocalDate, today: LocalDate, locale: Locale = Locale.getDefault()): String = when (day) {
        today -> UiText.text("오늘")
        today.minusDays(1) -> UiText.text("어제")
        else -> {
            val pattern = android.text.format.DateFormat.getBestDateTimePattern(locale, if (day.year == today.year) "MMMd" else "yMMMd")
            day.format(DateTimeFormatter.ofPattern(pattern, locale))
        }
    }

    fun moment(context: Context, at: Long, between: String = " "): String {
        val zone = ZoneId.systemDefault()
        val time = android.text.format.DateFormat.getTimeFormat(context).format(Date(at))
        return day(PhotoLine.dayOf(at, zone), LocalDate.now(zone), context.resources.configuration.locales[0]) + between + time
    }

    fun sentAt(context: Context, at: Long): String = UiText.format("{0}에 Mac으로 보냈어요", moment(context, at))

    fun choose(photos: Boolean, count: Int) = UiText.format(if (photos) "{0}장 보내기" else "{0}개 보내기", count)

    fun again(count: Int) = UiText.format("{0}장 다시 보내기", count)

    fun going(kinds: Set<Boolean>, total: Int, received: Int = 0, linked: Boolean = true): String {
        val photos = kinds.singleOrNull()
        return when {
            !linked -> UiText.format(when (photos) {
                true -> "사진 {0}장, 연결되면 보내요"
                false -> "파일 {0}개, 연결되면 보내요"
                null -> "사진과 파일 {0}개, 연결되면 보내요"
            }, total - received)
            total == 1 -> UiText.text(if (photos == false) "파일 보내는 중" else "사진 보내는 중")
            received == 0 -> UiText.format(when (photos) {
                true -> "사진 {0}장 보내는 중"
                false -> "파일 {0}개 보내는 중"
                null -> "사진과 파일 {0}개 보내는 중"
            }, total)
            else -> UiText.format(when (photos) {
                true -> "사진 {0}장 가운데 {1}장 보냄"
                false -> "파일 {0}개 가운데 {1}개 보냄"
                null -> "사진과 파일 {0}개 가운데 {1}개 보냄"
            }, total, received)
        }
    }
}
