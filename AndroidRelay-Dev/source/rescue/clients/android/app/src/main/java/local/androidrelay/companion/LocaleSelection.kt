package local.androidrelay.companion
internal object LocaleSelection {
 private fun known(tag: String?): String? = tag?.substringBefore('-')?.takeIf { it in setOf("ko", "en") }
 fun choose(applicationLanguage: String?, preference: String?, deviceLanguage: String?): String =
  known(applicationLanguage) ?: known(preference) ?: if (known(deviceLanguage) == "ko") "ko" else "en"
}
