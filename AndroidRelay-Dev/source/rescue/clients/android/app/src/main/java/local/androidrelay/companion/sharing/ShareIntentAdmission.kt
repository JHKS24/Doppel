package local.androidrelay.companion.sharing

import android.content.ClipData
import android.content.ClipDescription
import android.content.Intent
import android.net.Uri
import local.androidrelay.companion.clipboard.ShareClipboardSensitivity

internal object ShareIntentAdmission {
    const val MAX_ITEMS = 16
    enum class Problem { INVALID_INPUT, TOO_MANY_ITEMS, INVALID_URI }
    class Rejected(val problem: Problem) : IllegalArgumentException(problem.name)
    fun validURI(value: String): Boolean {
        if (value.length !in 1..4096) return false
        if (!value.startsWith("content://")) return false
        return value.removePrefix("content://").substringBefore('/').substringBefore('?').substringBefore('#').isNotBlank()
    }
    fun routesToFiles(action: String?, hasStream: Boolean, hasText: Boolean, hasURI: Boolean): Boolean =
        action == Intent.ACTION_SEND_MULTIPLE || hasStream || hasURI && !hasText
    fun isFileInput(input: Intent): Boolean = routesToFiles(input.action, input.hasExtra(Intent.EXTRA_STREAM),
        input.hasExtra(Intent.EXTRA_TEXT), input.data != null || (input.clipData?.itemCount ?: 0) > 0 && input.clipData?.getItemAt(0)?.uri != null)
    fun validShape(action: String?, values: List<String>): Boolean =
        action in setOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE) && values.size in 1..MAX_ITEMS &&
            (action != Intent.ACTION_SEND || values.size == 1) && values.all(::validURI)
    @Suppress("DEPRECATION") fun sanitizeFilesResult(input: Intent): Result<Intent> = runCatching {
        if (input.action !in setOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) throw Rejected(Problem.INVALID_INPUT)
        val values = linkedSetOf<Uri>()
        fun checkCount(count: Int) { if (count > MAX_ITEMS) throw Rejected(Problem.TOO_MANY_ITEMS) }
        fun add(uri: Uri?) { if (uri != null) { checkCount(values.size + if (uri in values) 0 else 1); values.add(uri) } }
        if (input.action == Intent.ACTION_SEND_MULTIPLE) {
            val streams = input.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            checkCount(streams?.size ?: 0); streams?.forEach(::add)
        } else add(input.getParcelableExtra(Intent.EXTRA_STREAM))
        input.clipData?.let { clip -> checkCount(clip.itemCount); repeat(clip.itemCount) { add(clip.getItemAt(it).uri) } }
        add(input.data)
        if (!values.all { validURI(it.toString()) }) throw Rejected(Problem.INVALID_URI)
        if (!validShape(input.action, values.map { it.toString() })) throw Rejected(Problem.INVALID_INPUT)
        val mime = input.type?.takeIf { it.length <= 255 && it.matches(Regex("[A-Za-z0-9!#$&^_.+-]+/[A-Za-z0-9!#$&^_.+*-]+")) } ?: "application/octet-stream"
        Intent(input.action).apply {
            type = mime
            if (input.action == Intent.ACTION_SEND_MULTIPLE) putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(values))
            else putExtra(Intent.EXTRA_STREAM, values.single())
            putExtra(ClipDescription.EXTRA_IS_SENSITIVE, ShareClipboardSensitivity.isSensitive(input))
            clipData = ClipData("", arrayOf(mime), ClipData.Item(values.first())).apply { values.drop(1).forEach { addItem(ClipData.Item(it)) } }
            flags = input.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
        }
    }
    @Suppress("DEPRECATION") fun uris(input: Intent): List<Uri> =
        if (input.action == Intent.ACTION_SEND_MULTIPLE) input.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        else listOfNotNull(input.getParcelableExtra(Intent.EXTRA_STREAM))
}
