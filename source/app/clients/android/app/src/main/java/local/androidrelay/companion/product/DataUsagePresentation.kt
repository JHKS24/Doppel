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

    fun value(reading: DataUsageReading): String? = (reading as? DataUsageReading.Measured)?.let { ProductSize.text(it.bytes) }

    fun detail(reading: DataUsageReading): String = when (reading) {
        is DataUsageReading.Measured -> UiText.format("{0}만", ProductName.app)
        DataUsageReading.Checking -> UiText.text("사용량을 확인하고 있어요")
        DataUsageReading.Unavailable -> UiText.text("이 폰에서는 사용량을 알 수 없어요")
    }

    const val NOTE_KEY = "오늘 0시부터 {0}이 모바일 데이터로 주고받은 양이에요. 실시간 속도가 아니며 Wi-Fi와 다른 앱 사용량은 빼고 계산해요."
    fun note(): String = UiText.format(NOTE_KEY, ProductName.app)
}
