package local.androidrelay.companion.product

import android.content.Context
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.InputMethodSubtype
import java.util.Locale

internal data class PhoneKeyboardLanguage(val languageTag: String?, val hasKorean: Boolean?) {
    companion object {
        fun tag(languageTag: String?, legacyLocale: String?): String? =
            (languageTag?.takeIf { it.isNotBlank() } ?: legacyLocale)?.replace('_', '-')
                ?.let { Locale.forLanguageTag(it).toLanguageTag() }?.takeUnless { it == "und" }

        fun from(current: String?, enabled: List<String?>?): PhoneKeyboardLanguage = PhoneKeyboardLanguage(
            current, enabled?.let { tags ->
                when {
                    tags.any { it?.substringBefore('-')?.equals("ko", true) == true } -> true
                    tags.any { it == null } -> null
                    else -> false
                }
            })

        @Suppress("DEPRECATION")
        fun observe(context: Context): PhoneKeyboardLanguage {
            val manager = context.getSystemService(InputMethodManager::class.java) ?: return from(null, null)
            fun language(subtype: InputMethodSubtype?) = subtype?.let { tag(it.languageTag, it.locale) }
            val current = runCatching { language(manager.currentInputMethodSubtype) }.getOrNull()
            val enabled = runCatching {
                val id = Settings.Secure.getString(context.contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
                val active = manager.enabledInputMethodList.firstOrNull { it.id == id } ?: return@runCatching null
                manager.getEnabledInputMethodSubtypeList(active, true).filter { it.mode == "keyboard" }.map(::language)
            }.getOrNull()
            return from(current, enabled)
        }
    }
}
