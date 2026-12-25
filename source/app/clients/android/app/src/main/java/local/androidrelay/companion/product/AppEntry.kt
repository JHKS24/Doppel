package local.androidrelay.companion.product

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import local.androidrelay.companion.MainActivity

internal object AppEntry {
    const val LAUNCH_FLAGS = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP

    fun open(context: Context, request: Int, action: String? = null, data: Uri? = null, extra: Pair<String, String>? = null): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).setAction(action).setData(data)
            .addFlags(LAUNCH_FLAGS)
        if (extra != null) intent.putExtra(extra.first, extra.second)
        return PendingIntent.getActivity(context, request, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }
}
