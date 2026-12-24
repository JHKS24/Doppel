package local.androidrelay.companion.sharing

import java.io.File
import java.io.FileOutputStream

internal data class PhotoNumber(val id: Long, val modified: Long) {
    companion object {
        private val forms = listOf(Regex("content://media/[^/]+/images/media/(\\d+)"),
            Regex("content://com\\.android\\.providers\\.media\\.documents/document/image(?:%3A|:)(\\d+)"))

        fun idOf(uri: String): Long? = forms.firstNotNullOfOrNull { it.matchEntire(uri) }?.groupValues?.get(1)?.toLongOrNull()
    }
}

internal class SentPhotoLog(private val file: File, private val most: Int = MOST) {
    private data class Sent(val mac: String, val photo: PhotoNumber)

    private val sent = LinkedHashMap<Sent, Long>()
    private var lines = 0
    private var loaded = false

    @Synchronized fun at(mac: String, photo: PhotoNumber): Long? { load(); return sent[Sent(mac, photo)] }

    @Synchronized fun add(mac: String, photo: PhotoNumber, at: Long) {
        load()
        val key = Sent(mac, photo)
        put(key, at)
        if (lines >= most * 2) { rewrite(); return }
        file.parentFile?.mkdirs()
        FileOutputStream(file, true).use { it.write(line(key, at).toByteArray()) }
        lines++
    }

    @Synchronized fun forget(mac: String) {
        load()
        if (sent.keys.removeAll { it.mac == mac }) rewrite()
    }

    @Synchronized fun load() {
        if (loaded) return
        val text = if (file.isFile) file.readText() else ""
        var broken = text.isNotEmpty() && !text.endsWith('\n')
        text.lineSequence().filter(String::isNotEmpty).forEach { row ->
            val parts = row.split(' ')
            val numbers = parts.drop(1).mapNotNull(String::toLongOrNull)
            if (parts.size == 4 && numbers.size == 3) put(Sent(parts[0], PhotoNumber(numbers[0], numbers[1])), numbers[2]) else broken = true
            lines++
        }
        loaded = true
        if (broken || lines > most * 2) rewrite()
    }

    private fun put(key: Sent, at: Long) {
        sent.remove(key)
        sent[key] = at
        if (sent.size > most) sent.keys.iterator().run { next(); remove() }
    }

    private fun rewrite() {
        lines = sent.size
        if (sent.isEmpty()) { file.delete(); return }
        SendOrderFiles.replace(file, sent.entries.joinToString("") { (key, at) -> line(key, at) })
    }

    private fun line(key: Sent, at: Long) = "${key.mac} ${key.photo.id} ${key.photo.modified} $at\n"

    companion object { const val MOST = 5_000 }
}
