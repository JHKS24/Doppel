package local.androidrelay.companion.product

import android.Manifest
import android.app.Activity
import android.app.Dialog
import android.widget.LinearLayout
import local.androidrelay.companion.UiText

internal class ProductPermissionSheets(private val activity: Activity) {
    class Item(val title: String, val detail: String, val glyph: String)

    private val ui = ProductComponents(activity, ProductTheme(activity))

    private fun icon(name: String) = ProductGlyphView(activity, name, ui.theme.secondary).apply {
        layoutParams = LinearLayout.LayoutParams(ui.theme.dp(24), ui.theme.dp(24))
    }

    fun ask(feature: String, items: List<Item>, refuse: () -> Unit, allow: () -> Unit): Dialog = ui.sheet(
        UiText.text(asking.getValue(feature)),
        content = ui.sheetRows(*items.map { ui.row(it.title, it.detail, leading = icon(it.glyph)) }.toTypedArray()),
        actions = listOf(
            ProductDialogAction(UiText.text("허용 안 함")) { refuse() },
            ProductDialogAction(UiText.text("허용"), ProductDialogAction.Role.PRIMARY) { allow() },
        ),
        onCancel = refuse,
    )

    fun step(title: String, description: String, failure: String?, actions: List<ProductDialogAction>, onCancel: () -> Unit): Dialog =
        ui.sheet(title, description, failure?.let { ui.body(it) }, actions, onCancel = onCancel)

    fun files(folder: () -> Unit, everything: () -> Unit, cancel: () -> Unit, dismissed: () -> Unit) {
        lateinit var dialog: Dialog
        fun choice(title: String, detail: String, glyph: String, run: () -> Unit) =
            ui.row(UiText.text(title), UiText.text(detail), leading = icon(glyph)) { dialog.dismiss(); run() }
        dialog = ui.sheet(UiText.text("Mac에서 볼 파일을 골라 주세요"),
            UiText.text("고른 곳에는 Mac에서 파일을 저장하고 폴더도 만들 수 있어요."),
            ui.sheetRows(choice("선택한 폴더만 공유", "고른 폴더와 그 안의 폴더만 보여요", "folder", folder),
                choice("모든 파일", "폰 저장소 전체가 보여요", "phone", everything)),
            listOf(ProductDialogAction(UiText.text("취소")) { cancel() }), onCancel = cancel, onDismiss = dismissed)
    }

    companion object {
        val asking = mapOf(
            "notifications" to "Mac에서 알림을 보려면 허용해 주세요",
            "messages" to "Mac에서 문자를 쓰려면 허용해 주세요",
            "calls" to "Mac에서 전화를 쓰려면 허용해 주세요",
            "photos" to "Mac에서 사진을 보려면 허용해 주세요",
        )
        private val features = mapOf("notifications" to "bell", "messages" to "chat", "calls" to "call", "photos" to "photo")
        private val permissions = mapOf(
            Manifest.permission.SEND_SMS to "send",
            Manifest.permission.READ_PHONE_STATE to "phone",
            Manifest.permission.READ_CALL_LOG to "clock",
            Manifest.permission.BLUETOOTH_CONNECT to "speaker",
        )

        fun glyph(feature: String, permission: String?) = permissions[permission] ?: features.getValue(feature)
    }
}
