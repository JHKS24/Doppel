package local.androidrelay.companion
internal object LocaleSelection {
 fun choose(applicationLanguage: String?, preference: String?): String = applicationLanguage?.substringBefore('-')?.takeIf { it in setOf("ko", "en") } ?: preference?.takeIf { it in setOf("ko", "en") } ?: "ko"
}
