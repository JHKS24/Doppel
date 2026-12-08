package local.androidrelay.companion.product

import local.androidrelay.companion.UiText
import java.util.Locale

internal sealed interface DataUsageReading {
    object Checking : DataUsageReading
    object Unavailable : DataUsageReading
    data class Measured(val bytes: Long) : DataUsageReading
}

internal object DataUsagePresentation {
    fun title(): String = UiText.text("오늘 쓴 모바일 데이터")

    fun detail(reading: DataUsageReading): String = when (reading) {
        is DataUsageReading.Measured -> UiText.format("{0}, {1}만", size(reading.bytes), ProductName.app)
        DataUsageReading.Checking -> UiText.text("사용량을 확인하고 있어요")
        DataUsageReading.Unavailable -> UiText.text("이 휴대폰에서는 사용량을 알 수 없어요")
    }

    const val NOTE_KEY = "오늘 0시부터 {0}이 모바일 데이터로 주고받은 양이에요. 실시간 속도가 아니며 Wi-Fi와 다른 앱 사용량은 빼고 계산해요."
    fun note(): String = UiText.format(NOTE_KEY, ProductName.app)

    fun size(bytes: Long): String {
        if (bytes < 1000) return "$bytes B"
        val units = listOf("KB", "MB", "GB", "TB")
        var value = bytes / 1000.0
        var unit = 0
        while (value >= 1000 && unit < units.lastIndex) { value /= 1000; unit++ }
        return String.format(Locale.US, if (value < 100) "%.1f %s" else "%.0f %s", value, units[unit])
    }
}
