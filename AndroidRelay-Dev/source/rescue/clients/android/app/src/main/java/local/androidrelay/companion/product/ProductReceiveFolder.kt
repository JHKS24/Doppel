package local.androidrelay.companion.product

import android.app.Activity
import android.app.AlertDialog
import android.view.View
import android.widget.EditText
import local.androidrelay.companion.UiText

internal object ProductReceiveFolder {
    fun row(activity: Activity, ui: ProductComponents): View {
        val row = ui.settingsRow("files", UiText.text("받은 파일 폴더"), "--", action = { edit(activity) })
        val render: () -> Unit = {
            val folder = ProductStorageModel.snapshot?.receiveFolder ?: ProductStorage.receiveFolder(activity)
            val line = UiText.format("다운로드/{0}", folder)
            ui.rowSubtitle(row)?.let { if (it.text.toString() != line) it.text = line }
            ui.enabled(row, !ProductStorageModel.busy)
        }
        row.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) { ProductStorageModel.addListener(render); render() }
            override fun onViewDetachedFromWindow(view: View) { ProductStorageModel.removeListener(render) }
        })
        render()
        return row
    }

    fun edit(activity: Activity) {
        val field = EditText(activity).apply {
            setText(ProductStorageModel.snapshot?.receiveFolder ?: ProductStorage.receiveFolder(activity))
            setSelection(text.length)
            hint = UiText.text("폴더 이름")
            setSingleLine()
        }
        val dialog = AlertDialog.Builder(activity).setTitle(UiText.text("받은 파일 폴더"))
            .setMessage(UiText.text("다운로드 안의 폴더 이름이에요. 새로 받는 파일부터 적용돼요."))
            .setView(field).setNegativeButton(UiText.text("취소"), null).setPositiveButton(UiText.text("저장"), null).create()
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                val name = field.text.toString()
                if (!validName(name)) {
                    field.error = UiText.text("폴더 이름을 확인해 주세요")
                } else { dialog.dismiss(); ProductStorageModel.change(activity) { ProductStorage.setReceiveFolder(it, name) } }
            }
        }
        dialog.show()
    }

    fun validName(name: String): Boolean =
        name.codePointCount(0, name.length) in 1..64 && name != "." && name != ".." &&
            name.none { it == '/' || it == '\\' || Character.isISOControl(it) }
}
