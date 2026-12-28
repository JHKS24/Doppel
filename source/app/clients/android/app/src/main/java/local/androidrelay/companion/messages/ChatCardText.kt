package local.androidrelay.companion.messages

import org.json.JSONArray
import org.json.JSONObject

internal object ChatCardText {
    private const val MAX_DEPTH = 24

    fun isCard(mime: String): Boolean = messageMediaType(mime).endsWith("+json")

    fun read(mime: String, body: String): String {
        if (!isCard(mime)) return body
        val root = try { JSONObject(body) } catch (_: org.json.JSONException) { return "" }
        val message = root.optJSONObject("message")
        val card = message?.optJSONObject("generalPurposeCard")
        val carousel = message?.optJSONObject("generalPurposeCardCarousel")
        val holder = card ?: carousel ?: root
        val lines = mutableListOf<String>()
        lines.addText(holder, "messageHeader")
        card?.optJSONObject("content")?.let { content(it, lines) }
        carousel?.optJSONArray("content")?.each { content(it, lines) }
        root.optJSONObject("layout")?.let { layout(it, lines, 0) }
        buttons(root.optJSONArray("suggestions"), lines)
        lines.addText(holder, "messageFooter")
        return lines.joinToString("\n")
    }

    private fun content(value: JSONObject, lines: MutableList<String>) {
        lines.addText(value, "title")
        lines.addText(value, "description")
        buttons(value.optJSONArray("suggestions"), lines)
    }

    private fun layout(value: JSONObject, lines: MutableList<String>, depth: Int) {
        if (depth > MAX_DEPTH || value.opt("visibility") in listOf("gone", "invisible")) return
        lines.addText(value, "text")
        value.optJSONArray("children")?.each { layout(it, lines, depth + 1) }
        value.optJSONObject("click")?.optJSONObject("action")?.let { link(it)?.let { url -> lines.append(url) } }
    }

    private fun buttons(values: JSONArray?, lines: MutableList<String>) {
        values?.each { value ->
            val action = value.optJSONObject("action") ?: return@each
            val url = link(action) ?: return@each
            lines.append(listOfNotNull(action.words("displayText"), url).joinToString(" "))
        }
    }

    private fun link(action: JSONObject): String? =
        action.optJSONObject("urlAction")?.optJSONObject("openUrl")?.words("url")

    private fun JSONObject.words(key: String): String? = (opt(key) as? String)?.trim()?.takeIf { it.isNotEmpty() }
    private fun MutableList<String>.addText(value: JSONObject, key: String) { value.words(key)?.let { append(it) } }
    private fun MutableList<String>.append(line: String) { if (lastOrNull() != line) add(line) }
    private fun JSONArray.each(action: (JSONObject) -> Unit) { for (index in 0 until length()) optJSONObject(index)?.let(action) }
}
