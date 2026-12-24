package local.androidrelay.companion.product.send

import android.app.Activity
import android.content.Intent
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductFileAccess
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.sharing.RecentShareCatalog

internal object FolderChoice {
    fun take(activity: Activity, settings: ProductSettings, data: Intent): String? {
        val uri = data.data ?: return null
        return runCatching { RecentShareCatalog.saveFileTree(activity, uri, data.flags) }.fold({
            ProductFileAccess.saveChoice(true, settings::set)?.let { return it }
            val writable = activity.contentResolver.persistedUriPermissions.any { it.uri == uri && it.isWritePermission }
            if (writable) UiText.text("선택한 폴더와 하위 폴더를 Mac에서 볼 수 있어요.")
            else UiText.text("선택한 폴더는 Mac에서 읽기만 할 수 있어요.")
        }, { UiText.text("이 폴더의 읽기 권한을 유지하지 못했어요. 다른 폴더를 선택해 주세요.") })
    }
}
