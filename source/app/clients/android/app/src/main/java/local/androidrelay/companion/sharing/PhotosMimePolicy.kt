package local.androidrelay.companion.sharing

object PhotosMimePolicy {
    fun supports(mime: String): Boolean = mime.matches(Regex("(?:image|video)/[A-Za-z0-9!#$&^_.+\\-]+"))
}
