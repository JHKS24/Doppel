package local.androidrelay.companion.product

import android.app.Activity
import android.app.Dialog
import android.view.View
import android.widget.EditText
import java.util.concurrent.Executors
import local.androidrelay.companion.UiText

internal object ProductReceiveFolder {
    private val writer = Executors.newSingleThreadExecutor { Thread(it, "receive-folder").apply { isDaemon = true } }
    private val listeners = LinkedHashSet<() -> Unit>()
    private var refused = false
    private var editor: Pair<Dialog, EditText>? = null
    val typed get() = editor?.takeIf { it.first.isShowing }?.second?.text?.toString()

    fun dismiss() {
        editor?.first?.dismiss()
        editor = null
    }

    fun row(activity: Activity, ui: ProductComponents): View {
        val row = ui.row(UiText.text("받은 파일 폴더"), action = { edit(activity) })
        val render: () -> Unit = {
            val folder = ProductStorage.receiveFolder(activity)
            val line = UiText.format("다운로드/{0}", folder)
            if (refused) row.showDetail(UiText.text("저장하지 못했어요. 다시 시도해 주세요."), ui.theme.warning) else row.showDetail(line)
        }
        row.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) { listeners += render; render() }
            override fun onViewDetachedFromWindow(view: View) { listeners -= render }
        })
        render()
        return row
    }

    fun edit(activity: Activity, typed: String? = null) {
        val ui = ProductComponents(activity)
        val field = ui.field(UiText.text("폴더 이름")).apply {
            setText(typed ?: ProductStorage.receiveFolder(activity))
            setSelection(text.length)
        }
        editor = ui.edit(UiText.text("받은 파일 폴더"), field,
            UiText.text("다운로드 안의 폴더 이름이에요. 새로 받는 파일부터 적용돼요."), validate = {
                if (validName(it.trim())) null else UiText.text("폴더 이름을 확인해 주세요")
            }) { name ->
            val app = activity.applicationContext
            writer.execute {
                val failed = runCatching { ProductStorage.setReceiveFolder(app, name.trim()) }.isFailure
                activity.runOnUiThread {
                    refused = failed
                    listeners.toList().forEach { it() }
                }
            }
            true
        } to field
    }

    fun validName(name: String): Boolean =
        name.codePointCount(0, name.length) in 1..64 && name != "." && name != ".." &&
            name.none { it == '/' || it == '\\' || Character.isISOControl(it) }
}
