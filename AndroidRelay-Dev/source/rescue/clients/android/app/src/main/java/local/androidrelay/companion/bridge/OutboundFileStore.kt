package local.androidrelay.companion.bridge

import local.androidrelay.companion.UiText

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID

data class OutboundFileRecord(
    val id: String,
    val fileName: String,
    val mimeType: String,
    val byteCount: Long,
    val sha256: String,
    val offeredAtEpochMilliseconds: Long,
) {
    fun json(): JSONObject = JSONObject()
        .put("id", id)
        .put("fileName", fileName)
        .put("mimeType", mimeType)
        .put("byteCount", byteCount)
        .put("sha256", sha256)
        .put("offeredAtEpochMilliseconds", offeredAtEpochMilliseconds)

    companion object {
        fun parse(value: String): OutboundFileRecord? = try {
            val json = JSONObject(value)
            OutboundFileRecord(
                id = json.getString("id"),
                fileName = TransferContract.safeFileName(json.getString("fileName")),
                mimeType = json.optString("mimeType", "application/octet-stream"),
                byteCount = json.getLong("byteCount"),
                sha256 = json.getString("sha256").lowercase(),
                offeredAtEpochMilliseconds = json.getLong("offeredAtEpochMilliseconds"),
            ).takeIf {
                TransferContract.isValidTransferID(it.id) &&
                    TransferContract.isValidSHA256(it.sha256) &&
                    it.byteCount in 0..TransferContract.MAX_FILE_BYTES
            }
        } catch (_: Exception) {
            null
        }
    }
}

object OutboundFileStore {
    @Synchronized
    fun stage(context: Context, uri: Uri): OutboundFileRecord {
        val resolver = context.contentResolver
        val displayName = resolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (index >= 0 && cursor.moveToFirst()) cursor.getString(index) else null
        }
        val id = UUID.randomUUID().toString()
        val directory = directory(context).apply {
            if (!exists() && !mkdirs()) error(UiText.text("파일 전송 임시 폴더를 만들지 못했어요."))
        }
        val partial = File(directory, "$id.partial")
        val payload = File(directory, "$id.bin")
        val metadata = File(directory, "$id.json")
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var byteCount = 0L
            resolver.openInputStream(uri).use { input ->
                requireNotNull(input) { UiText.text("선택한 파일을 열지 못했어요.") }
                FileOutputStream(partial).use { output ->
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        byteCount += count
                        require(byteCount <= TransferContract.MAX_FILE_BYTES) { UiText.text("파일이 2 GB 전송 한도를 넘어요.") }
                        digest.update(buffer, 0, count)
                        output.write(buffer, 0, count)
                    }
                    output.fd.sync()
                }
            }
            check(partial.renameTo(payload)) { UiText.text("파일 전송 준비를 마치지 못했어요.") }
            val record = OutboundFileRecord(
                id = id,
                fileName = TransferContract.safeFileName(displayName ?: uri.lastPathSegment ?: "file"),
                mimeType = resolver.getType(uri) ?: "application/octet-stream",
                byteCount = byteCount,
                sha256 = digest.digest().joinToString("") { "%02x".format(it) },
                offeredAtEpochMilliseconds = System.currentTimeMillis(),
            )
            metadata.writeText(record.json().toString(), Charsets.UTF_8)
            bumpRevision(context)
            return record
        } catch (error: Exception) {
            partial.delete()
            payload.delete()
            metadata.delete()
            throw error
        }
    }

    @Synchronized
    fun list(context: Context): List<OutboundFileRecord> = directory(context)
        .listFiles { file -> file.isFile && file.extension == "json" }
        .orEmpty()
        .mapNotNull { metadata ->
            OutboundFileRecord.parse(runCatching { metadata.readText(Charsets.UTF_8) }.getOrNull() ?: return@mapNotNull null)
                ?.takeIf { record -> payload(context, record.id)?.length() == record.byteCount }
        }
        .sortedByDescending { it.offeredAtEpochMilliseconds }

    @Synchronized
    fun payload(context: Context, id: String): File? {
        if (!TransferContract.isValidTransferID(id)) return null
        val file = File(directory(context), "$id.bin")
        return file.takeIf { it.isFile }
    }

    @Synchronized
    fun acknowledge(context: Context, id: String): Boolean {
        if (!TransferContract.isValidTransferID(id)) return false
        val payload = File(directory(context), "$id.bin")
        val metadata = File(directory(context), "$id.json")
        val payloadRemoved = !payload.exists() || payload.delete()
        val metadataRemoved = !metadata.exists() || metadata.delete()
        if (payloadRemoved && metadataRemoved) bumpRevision(context)
        return payloadRemoved && metadataRemoved
    }

    fun json(context: Context): JSONObject {
        val files = JSONArray()
        list(context).forEach { files.put(it.json()) }
        return JSONObject().put("schemaVersion", 1).put("files", files)
    }

    fun revision(context: Context): Long =
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE).getLong(KEY_REVISION, 0)

    private fun bumpRevision(context: Context) {
        val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
        preferences.edit().putLong(KEY_REVISION, preferences.getLong(KEY_REVISION, 0) + 1).commit()
    }

    private fun directory(context: Context): File = File(context.filesDir, DIRECTORY)

    private const val DIRECTORY = "relay-outbox"
    private const val PREFERENCES = "file_bridge"
    private const val KEY_REVISION = "revision"
}
