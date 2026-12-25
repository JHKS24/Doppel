package local.androidrelay.companion.product.v4

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.provider.MediaStore

internal object V4HelperPick {
    const val PHOTOS = 916
    const val FILES = 917
    private const val MOST_PHOTOS = 10

    fun handles(code: Int) = code == PHOTOS || code == FILES

    fun photos(activity: Activity) {
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MOST_PHOTOS)
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("image/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        runCatching { activity.startActivityForResult(intent, PHOTOS) }
    }

    fun files(activity: Activity) {
        runCatching {
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true), FILES)
        }
    }

    fun picked(data: Intent) {
        val uris = data.clipData?.let { clip -> (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri } } ?: listOfNotNull(data.data)
        val values = uris.map { it.toString() }.distinct()
        if (values.isNotEmpty()) HelperScreenModel.actions?.addUris(values)
    }
}
