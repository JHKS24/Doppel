package local.androidrelay.companion.product.v4

import android.app.Activity
import android.content.Context
import android.content.Intent

internal object V4HelperBrowser {
    private const val SESSION = "android.support.customtabs.extra.SESSION"

    fun isSignInPage(url: String): Boolean = runCatching {
        val uri = java.net.URI(url)
        uri.scheme == "https" && uri.host == "auth.openai.com" && (uri.port == -1 || uri.port == 443) &&
            uri.rawPath == "/api/accounts/authorize" && uri.rawUserInfo == null
    }.getOrDefault(false)

    fun open(context: Context, url: String): Boolean {
        if (!isSignInPage(url)) return false
        val intent = Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)
            .putExtras(android.os.Bundle().apply { putBinder(SESSION, null) })
        if (context !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return runCatching { context.startActivity(intent) }.isSuccess
    }
}
