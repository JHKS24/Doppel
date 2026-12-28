package local.androidrelay.companion
internal object LocaleSelection {
 private fun known(tag: String?): String? = tag?.substringBefore('-')?.takeIf { it in setOf("ko", "en") }
 fun migrate(applicationLanguages: String, legacy: String, install: (String) -> Unit, clear: () -> Unit) {
  if (applicationLanguages.isEmpty()) known(legacy)?.let(install)
  clear()
 }
 fun choose(applicationLanguages: String?, deviceLanguage: String?, legacyPreference: () -> String?): String =
  known(applicationLanguages?.substringBefore(',') ?: legacyPreference()) ?: known(deviceLanguage) ?: "en"
}
