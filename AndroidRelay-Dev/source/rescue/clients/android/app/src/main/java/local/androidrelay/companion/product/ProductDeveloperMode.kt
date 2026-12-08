package local.androidrelay.companion.product

import android.content.Context

internal object ProductDeveloperMode {
    fun enabled(context: Context) = context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).getBoolean("developer", false)
}
