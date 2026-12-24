package local.androidrelay.companion.product

import android.Manifest
import android.content.Context
import android.graphics.Bitmap
import android.provider.ContactsContract
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream

    private val contactDirectory = ContactDirectorySnapshot<JSONObject> { it.toString().toByteArray(Charsets.UTF_8).size }
    internal fun ProductDevice.contacts(context: Context, parameters: JSONObject = JSONObject(), stable: Boolean = false): JSONObject {
        if (stable) return stableContacts(context, parameters)
        val offset = parameters.optString("offset", "0").toIntOrNull()?.also { require(it >= 0) { "size" } }
            ?: throw IllegalArgumentException("size")
        var nextOffset: Int? = null
        val result = JSONArray(); val allowed = granted(context,Manifest.permission.READ_CONTACTS)
        if (allowed) context.contentResolver.query(ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone._ID,ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                ContactsContract.CommonDataKinds.Phone.NUMBER,ContactsContract.CommonDataKinds.Phone.STARRED),null,null,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " ASC, " + ContactsContract.CommonDataKinds.Phone._ID + " ASC")?.use { c ->
            c.moveToPosition(offset - 1)
            var count = 0
            while(count < MAX_CONTACTS && c.moveToNext()) {
                result.put(JSONObject()
                .put("id",c.getLong(0).toString())
                .put("name",c.getString(1).orEmpty().take(MAX_CONTACT_CHARACTERS))
                .put("number",c.getString(2).orEmpty().take(MAX_CONTACT_CHARACTERS))
                .put("starred",c.getInt(3) != 0))
                count++
            }
            if (offset + count < c.count) nextOffset = offset + count
        }
        return JSONObject().put("granted",allowed).put("contacts",result)
            .put("nextOffset", nextOffset ?: JSONObject.NULL)
    }
    internal fun ProductDevice.contactProfile(context: Context, number: String): JSONObject {
        require(number.length in 1..300) { "size" }
        val result = JSONObject().put("name", JSONObject.NULL).put("photo", JSONObject.NULL)
        if (!granted(context, Manifest.permission.READ_CONTACTS)) return result
        val lookup = android.net.Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, android.net.Uri.encode(number))
        context.contentResolver.query(lookup, arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME,
            ContactsContract.PhoneLookup.PHOTO_THUMBNAIL_URI), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                result.put("name", cursor.getString(0)?.take(MAX_CONTACT_CHARACTERS) ?: JSONObject.NULL)
                val uri = cursor.getString(1)?.let(android.net.Uri::parse)
                if (uri != null) runCatching {
                    val bitmap = context.contentResolver.loadThumbnail(uri, android.util.Size(96, 96), null)
                    try {
                        val scaled = Bitmap.createScaledBitmap(bitmap, 96, 96, true)
                        try {
                            val buffer = ByteArrayOutputStream()
                            scaled.compress(Bitmap.CompressFormat.JPEG, 75, buffer)
                            val data = buffer.toByteArray()
                            if (data.size <= 24_576) result.put("photo", Base64.encodeToString(data, Base64.NO_WRAP))
                        } finally { if (scaled !== bitmap) scaled.recycle() }
                    } finally { bitmap.recycle() }
                }
            }
        }
        return result
    }
    private const val MAX_CONTACTS = 500
    private const val MAX_CONTACT_CHARACTERS = 300

private fun ProductDevice.stableContacts(context: Context, parameters: JSONObject): JSONObject {
    if (!granted(context, Manifest.permission.READ_CONTACTS)) {
        contactDirectory.clear()
        return JSONObject().put("granted", false).put("contacts", JSONArray()).put("nextOffset", JSONObject.NULL)
    }
    val offset = parameters.optString("offset", "0").toIntOrNull() ?: error("size")
    val expected = parameters.optString("snapshotRevision").toLongOrNull()
    val page = contactDirectory.page(ProductSignals.contactsRevision(), expected, offset) {
        val values = mutableListOf<JSONObject>()
        val fields = arrayOf(ContactsContract.CommonDataKinds.Phone._ID, ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
            ContactsContract.CommonDataKinds.Phone.NUMBER, ContactsContract.CommonDataKinds.Phone.STARRED)
        val cursor = context.contentResolver.query(ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            fields, null, null, fields[1] + " ASC, " + fields[0] + " ASC") ?: error("unavailable")
        cursor.use { c ->
            var bytes = 0L
            while (c.moveToNext()) {
                val contact = JSONObject().put("id", c.getLong(0).toString())
                    .put("name", c.getString(1).orEmpty().take(MAX_CONTACT_CHARACTERS))
                    .put("number", c.getString(2).orEmpty().take(MAX_CONTACT_CHARACTERS)).put("starred", c.getInt(3) != 0)
                bytes += contact.toString().toByteArray(Charsets.UTF_8).size
                check(bytes <= 8_388_608) { "size" }
                values.add(contact)
            }
        }
        values
    }
    return JSONObject().put("granted", true).put("contacts", JSONArray(page.entries))
        .put("nextOffset", page.next ?: JSONObject.NULL).put("snapshotRevision", page.revision.toString())
}
