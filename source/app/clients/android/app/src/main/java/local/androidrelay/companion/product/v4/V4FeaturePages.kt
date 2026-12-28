package local.androidrelay.companion.product.v4

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.UiText
import local.androidrelay.companion.adb.AdbSetupGuide
import local.androidrelay.companion.adb.adbSetupState
import local.androidrelay.companion.clipboard.BackgroundClipboard
import local.androidrelay.companion.clipboard.ClipboardCaptureHealth
import local.androidrelay.companion.product.*
import local.androidrelay.companion.sharing.RecentShareCatalog

internal class V4FeaturePages(private val host: V4PageHost, private val access: V4FeatureAccess) {
    companion object {
        const val SCREEN_CONSENT_SDK = Build.VERSION_CODES.S
        const val CONNECTION_NOTICE_SDK = Build.VERSION_CODES.TIRAMISU
    }

    private val activity = host.activity
    private val settings = host.settings
    private val ui = host.ui

    fun list(): LinearLayout = ui.column().apply {
        addView(ui.panel(*V4Features.order.map(::listRow).toTypedArray()))
        addView(everything())
        addView(ui.space(14))
        addView(ui.panel(
            host.live(host.waitingRequests) { waiting ->
                ui.row(UiText.text("권한 요청"), value = if (waiting > 0) UiText.format("{0}개", waiting) else null,
                    action = { host.go(V4PageHost.REQUESTS) })
            },
            ui.row(UiText.text("앱 권한"), action = { host.go(V4Destinations.settings(V4SettingsLayout.ACCESS)) }),
        ))
    }

    private fun everything(): View = ui.column().apply {
        addView(ui.space(14))
        addView(ui.ghostButton(UiText.text("모두 켜고 권한 요청")) {
            saved { ProductEnableAll.run(activity, settings) { host.callbacks.requestAccess(it) } }
        }.apply { tag = V4ViewTags.ENABLE_ALL }, LinearLayout.LayoutParams(-1, -2))
    }

    private fun listRow(feature: String): View {
        val title = V4Features.title(feature)
        val open = { host.go(V4Destinations.feature(feature)) }
        return host.live({ settings.enabled(feature) to access.status(feature) }, { it.second == ProductState.REQUIRED },
            { row, (on, _) -> (row as ProductRow).toggle?.isChecked = on }) { (on, state) ->
            if (state == ProductState.REQUIRED) ui.row(title, trailing = ui.smallButton(UiText.text("허용")) { host.callbacks.requestAccess(feature) }
                .apply { contentDescription = UiText.format("{0} 권한 허용", title) }, action = open)
                .apply { showDetail(UiText.text("권한이 필요해요"), ui.theme.warning) }
            else toggled(feature, title, on, open)
        }
    }

    private fun toggled(feature: String, title: String, on: Boolean, page: (() -> Unit)? = null): ProductRow {
        lateinit var row: ProductRow
        row = ui.switchRow(title, on, page = page) { if (!set(feature, it)) row.toggle?.isChecked = !it }
        return row
    }

    private fun set(feature: String, on: Boolean): Boolean {
        if (on == settings.enabled(feature)) return true
        if (!saved { settings.set(feature, on) }) return false
        if (on && access.needsAccess(feature)) host.callbacks.requestAccess(feature, enabling = true)
        return true
    }

    private fun saved(change: () -> Unit): Boolean = try { change(); true } catch (error: IllegalStateException) {
        if (error.message != "unavailable") throw error
        ui.toast(UiText.text("설정을 저장하지 못했어요. 다시 시도해 주세요."))
        false
    }

    fun page(feature: String): LinearLayout = ui.column().apply {
        if (feature == "files") addView(host.live({ FileAccessPresentation.folderNote(access.files()) }) { note ->
            ui.line(note.orEmpty()).apply {
                setPadding(ui.theme.dp(8), 0, ui.theme.dp(8), ui.theme.dp(16))
                visibility = if (note == null) View.GONE else View.VISIBLE
            }
        })
        addView(ui.panel(switch(feature)))
        addView(host.live({ host.alerts(feature) }, { alerts -> alerts.map { it.key } }, build = ::problems))
        addView(ui.sectionCaption(UiText.text(if (feature == "clipboard") "자동 공유" else "권한")))
        addView(ui.panel(*permissions(feature).toTypedArray()))
        when (feature) {
            "notifications" -> {
                addView(ui.sectionCaption(UiText.text("알림 내용")))
                addView(V4NotificationContent(host).view)
            }
            "messages" -> addView(ui.note(UiText.text("문자 목록과 답장은 Mac의 문자 화면에서 해요.")))
            "calls" -> addView(ui.note(UiText.text("전화 받기, 걸기, 최근 통화는 Mac의 전화 화면에서 해요.")))
            "screen" -> {
                addView(ui.space(14))
                addView(ui.panel(ui.row(UiText.text("화면 보호"), UiText.text("미러링하는 동안 폰 화면을 가려요"),
                    action = { host.go(V4PageHost.GUARD) })))
                addView(ui.note(UiText.text("화면 화질과 데이터 사용량은 Mac에서 조절해요.")))
            }
            else -> {
                addView(ui.space(14))
                addView(ui.panel(*sending(feature).toTypedArray()))
            }
        }
    }

    private fun switch(feature: String): View {
        val title = V4Features.switchTitle(feature)
        return host.live({ settings.enabled(feature) to access.status(feature) }, { true }, { row, (on, state) ->
            row as ProductRow
            row.toggle?.isChecked = on
            row.showDetail(missing(state), ui.theme.warning)
        }) { (on, state) ->
            toggled(feature, title, on).apply { showDetail(missing(state), ui.theme.warning) }
        }
    }

    private fun problems(alerts: List<HomeAlert>): View = ui.column().apply {
        if (alerts.isEmpty()) return@apply
        addView(ui.space(14))
        addView(ui.panel(*alerts.map { alert ->
            ui.row(alert.title, trailing = ui.enabled(ui.smallButton(UiText.text(alert.button)) { alert.action?.invoke() }.apply {
                contentDescription = alert.title + ", " + text
            }, alert.action != null)).apply { showDetail(alert.detail, if (alert.action == null) ui.theme.secondary else ui.theme.warning) }
        }.toTypedArray()))
    }

    private fun missing(state: ProductState) = if (state == ProductState.REQUIRED) UiText.text("권한이 필요해요") else ""

    private fun fileLine() = FileAccessPresentation.line(access.files(), RecentShareCatalog.selectedFolderName(activity))

    private fun chooseFiles(summary: FileAccessSummary) {
        if (FileAccessPresentation.reselectsFolder(summary)) host.callbacks.chooseRecentFilesFolder() else host.callbacks.chooseFileAccess()
    }

    private fun allowButton(title: String, ask: () -> Unit) = ui.smallButton(UiText.text("허용"), ask).apply { contentDescription = UiText.format("{0} 허용", title) }

    private fun setUpButton(title: String, open: () -> Unit) = ui.smallButton(UiText.text("설정", "action"), open).apply { contentDescription = "$title, $text" }

    private fun permission(title: String, granted: () -> Boolean, detail: () -> String? = { null }, optional: () -> Boolean = { false },
        button: (String, () -> Unit) -> View = ::allowButton, ask: () -> Unit): View =
        host.live({ Triple(granted(), detail(), optional()) }) { (allowed, line, skippable) ->
            ui.stateRow(title, ProductState.permission(allowed),
                if (allowed) null else button(title, ask),
                line, if (allowed) ask else null).apply { if (skippable && !allowed) showDetail(line ?: UiText.text("허용 필요")) }
        }

    fun permissions(feature: String): List<View> = when (feature) {
        "notifications" -> listOf(permission(UiText.text("알림 접근"),
            { ProductPermissions.hasNotificationAccess(activity) }) { host.callbacks.requestAccess("notifications") })
        "messages" -> listOf(
            permission(UiText.text("문자 읽기와 보내기"), {
                ProductDevice.granted(activity, Manifest.permission.READ_SMS) && ProductDevice.granted(activity, Manifest.permission.SEND_SMS)
            }) { host.callbacks.requestAccess("messages") },
            permission(UiText.text("SIM 확인"), { ProductDevice.granted(activity, Manifest.permission.READ_PHONE_STATE) }) {
                host.callbacks.requestAccess("messages")
            })
        "calls" -> {
            fun read() = CallCapabilityPresentation.ready(CallCapabilityReadiness.snapshot(activity))
            var ready = read()
            host.follow { ready = read() }
            CallCapability.values().filter { it !in CallCapabilityPresentation.optional }.map { capability ->
                permission(CallCapabilityPresentation.label(capability), { ready[capability] == true }) { host.callbacks.requestAccess("calls") }
            } + permission(CallCapabilityPresentation.label(CallCapability.HEADSET), { ready[CallCapability.HEADSET] == true }) {
                host.callbacks.beginBluetooth()
            } + permission(CallCapabilityPresentation.label(CallCapability.CONTACTS), { ready[CallCapability.CONTACTS] == true },
                { CallCapabilityPresentation.contactsNote(ready) }) { host.callbacks.beginContacts() }
        }
        "photos" -> listOf(permission(UiText.text("사진 접근"), { ProductPermissions.hasPhotoAccess(activity) },
            { if (ProductPermissions.hasPartialPhotoAccess(activity)) UiText.text("허용한 사진만 보여요") else null }) {
            if (ProductPermissions.hasPartialPhotoAccess(activity)) host.callbacks.askMorePhotos() else host.callbacks.requestAccess("photos")
        })
        "files" -> listOf(permission(UiText.text("파일 접근"), { !FileAccessPresentation.isProblem(access.files()) }, ::fileLine) {
            chooseFiles(access.files())
        })
        "clipboard" -> listOf(copyDetection())
        "screen" -> {
            fun read() = adbSetupState(activity)
            var adb = read()
            host.follow { adb = read() }
            listOfNotNull(
                if (Build.VERSION.SDK_INT < SCREEN_CONSENT_SDK) null
                else host.whileTrue(ui.row(UiText.text("화면 공유 승인"), UiText.text("ADB 없이도 화면을 볼 수 있어요"),
                    action = { ProductAccess.startScreenConsent(activity) })) { settings.allows(feature) },
                permission(UiText.text("ADB 페어링"), { AdbSetupGuide.ready(adb) }, { UiText.text(AdbSetupGuide.summary(adb, V4FeatureAccess.reachedByAdb())) },
                    optional = { V4FeatureAccess.reachedByAdb() }, button = ::setUpButton) {
                    host.go(V4PageHost.ADB)
                },
                systemSettings(),
            )
        }
        else -> emptyList()
    }

    private fun systemSettings(): View {
        fun allowed() = Settings.System.canWrite(activity)
        return permission(UiText.text("시스템 설정 바꾸기"), ::allowed,
            { if (allowed()) null else UiText.text("Mac에서 회전 가드를 쓸 때만 필요해요") }, optional = { true }) { ProductAccess.openSystemSettingsChange(activity) }
    }

    private fun copyDetection(): View = host.live({
        val health = BackgroundClipboard.health
        val state = health.state
        ClipboardHealthPresentation.status(state) to copyLine(state, health.lastSuccessAt)
    }) { (status, detail) ->
        val title = UiText.text("백그라운드 복사 감지")
        val open = { host.go(V4PageHost.ADB) }
        if (status == null) return@live ui.row(title, detail.orEmpty(), action = open)
        val issue = status == ProductState.REQUIRED
        ui.stateRow(title, status, if (issue) setUpButton(title, open) else null,
            detail, if (issue) null else open)
    }

    private fun copyLine(state: ClipboardCaptureHealth.State, last: Long) = if (state == ClipboardCaptureHealth.State.DISABLED && last <= 0) null
        else ClipboardHealthPresentation.line(state, last, System.currentTimeMillis())

    private fun sending(feature: String): List<View> = when (feature) {
        "photos" -> listOf(
            host.whileTrue(ui.row(UiText.text("사진 보내기"), action = { host.callbacks.pick(true) })) { settings.enabled(feature) },
            ui.row(UiText.text("미리 받아 둘 것"), action = { host.go(V4Destinations.DOWNLOAD) }),
            pace(),
        )
        "files" -> listOf(
            host.whileTrue(ui.row(UiText.text("파일 보내기"), action = { host.callbacks.pick(false) })) { settings.enabled(feature) },
            ui.row(UiText.text("다른 앱으로 공유하기"), UiText.text("Quick Share 등"), action = { host.callbacks.chooseSystemShare() }),
            ProductReceiveFolder.row(activity, ui),
        )
        "clipboard" -> listOf(
            host.whileTrue(ui.row(UiText.text("복사한 내용 보내기"), action = { host.callbacks.sendClipboard(asked = true) })) { settings.enabled(feature) },
        )
        else -> emptyList()
    }

    private fun pace(): View {
        lateinit var row: ProductRow
        fun show() = row.showValue(ProductSendPace.words(ProductSendPace.of(activity)))
        row = ui.row(UiText.text("보내기 움직임 속도"), mark = ProductMark.CHOOSE, action = {
            ui.choices(UiText.text("보내기 움직임 속도"), ProductSendPace.choices.map(ProductSendPace::words), ProductSendPace.choices.indexOf(ProductSendPace.of(activity))) {
                ProductSendPace.set(activity, ProductSendPace.choices[it])
                show()
            }
        })
        show()
        return row
    }

    fun accessPage(): LinearLayout = ui.column().apply {
        V4FeatureAccess.asked.forEach { feature ->
            addView(ui.sectionCaption(V4Features.title(feature)).apply {
                if (feature == V4FeatureAccess.asked.first()) setPadding(paddingLeft, 0, paddingRight, paddingBottom)
            })
            addView(ui.panel(*permissions(feature).toTypedArray()))
        }
        addView(ui.sectionCaption(UiText.text("이 폰")))
        addView(ui.panel(*listOfNotNull(connectionNotice(), systemSettings(), background()).toTypedArray()))
        addView(ui.space(14))
        addView(ui.panel(
            ui.row(UiText.text("앱 권한 확인"), UiText.text("빠진 권한을 차례로 물어요"), mark = ProductMark.NONE,
                action = { host.callbacks.requestAccess(null) }),
            ui.row(UiText.text("Android 설정에서 보기"), mark = ProductMark.OUTSIDE, action = {
                activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, android.net.Uri.parse("package:${activity.packageName}")))
            }),
        ))
        addView(ui.note(UiText.text("화면 공유 승인과 ADB 설정은 별도예요.")))
    }

    private fun connectionNotice(): View? = if (Build.VERSION.SDK_INT < CONNECTION_NOTICE_SDK) null else permission(UiText.text("연결 알림"),
        { ProductDevice.granted(activity, Manifest.permission.POST_NOTIFICATIONS) }) { host.callbacks.beginConnectionNotice() }

    private fun background(): View = permission(UiText.text("배터리 제한 없이 실행"), { ProductAccess.backgroundAllowed(activity) }) {
        activity.startActivity(ProductAccess.backgroundConnection(activity))
    }
}
