package local.androidrelay.companion.product

import android.os.Bundle
import android.view.View
import android.widget.LinearLayout

internal interface UiShellCallbacks {
    fun pick(photo: Boolean)
    fun sendClipboard(asked: Boolean = false)
    fun requestAccess(feature: String?, enabling: Boolean = false)
    fun beginContacts()
    fun beginBluetooth()
    fun beginConnectionNotice()
    fun askMorePhotos()
    fun chooseFileAccess()
    fun chooseSystemShare()
    fun chooseRecentFilesFolder()
    fun copyDiagnostics(words: String)
    fun resumeConnection()
    fun continuationViews(): List<View>
}

internal interface ProductUiShell {
    val rootView: View
    val column: LinearLayout
    val showsFeatures: Boolean
    fun shows(feature: String): Boolean
    fun render(force: Boolean = false)
    fun refresh()
    fun pause()
    fun resume()
    fun open(target: String, askPermission: Boolean)
    fun findSoundPicked(uri: android.net.Uri?)
    fun onBack(): Boolean
    fun save(out: Bundle)
    fun snack(message: String, action: String? = null, run: (() -> Unit)? = null)
    fun destroy()
}
