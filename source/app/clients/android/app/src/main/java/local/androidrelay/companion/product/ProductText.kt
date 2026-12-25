package local.androidrelay.companion.product

import android.graphics.text.LineBreakConfig
import android.os.Build
import android.widget.TextView

internal object ProductText {
    fun phraseBreaksAvailable(sdk: Int = Build.VERSION.SDK_INT): Boolean = sdk >= Build.VERSION_CODES.TIRAMISU

    fun phraseBreaks(view: TextView): TextView = view.apply {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return@apply
        lineBreakWordStyle = LineBreakConfig.LINE_BREAK_WORD_STYLE_PHRASE
        textLocalesFor(local.androidrelay.companion.UiText.language)?.let { textLocales = it }
    }

    fun textLocalesFor(language: String): android.os.LocaleList? =
        if (language == "en") null else android.os.LocaleList(java.util.Locale.KOREAN)
}
