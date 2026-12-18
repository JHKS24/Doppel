package local.androidrelay.companion

import local.androidrelay.companion.UiText

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.LinearLayout
import local.androidrelay.companion.product.FileAccessPresentation
import local.androidrelay.companion.product.ProductConnectionService
import local.androidrelay.companion.product.ProductPermissions
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductAccent
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductNotice
import local.androidrelay.companion.product.ProductPages
import local.androidrelay.companion.product.ProductStartup
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductUiRebuild
import local.androidrelay.companion.product.ProductUiShell
import local.androidrelay.companion.product.UiShellCallbacks
import local.androidrelay.companion.product.v4.V4Shell
import local.androidrelay.companion.bridge.ClipboardBridgeStore
import local.androidrelay.companion.clipboard.ClipboardOneTimeOffer
import local.androidrelay.companion.clipboard.ClipboardOneTimeRejected
import local.androidrelay.companion.clipboard.ClipboardOneTimeRejection
import local.androidrelay.companion.clipboard.ClipboardOneTimeState
import local.androidrelay.companion.clipboard.ClipboardPrivacy
import local.androidrelay.companion.clipboard.PrimaryClipboardCapture
import local.androidrelay.companion.clipboard.clipboardOfferOrder
import local.androidrelay.companion.product.ClipboardOneTimePresentation
import local.androidrelay.companion.relay.RelayStartupCoordinator
import local.androidrelay.companion.sharing.OutgoingFileStore
import local.androidrelay.companion.sharing.RecentShareCatalog
import java.util.concurrent.Executors

class MainActivity : local.androidrelay.companion.LocalizedActivity() {
    private lateinit var settings: ProductSettings
    private lateinit var components: ProductComponents
    private lateinit var pages: ProductPages
    private lateinit var content: LinearLayout
    private lateinit var permissions: ProductPermissions
    private lateinit var fileAccess: local.androidrelay.companion.product.ProductFileAccess
    private lateinit var shell: ProductUiShell
    private var builtAccent: String = ""
    private val shellCallbacks = object : UiShellCallbacks {
        override fun pick(photo: Boolean) = this@MainActivity.pick(photo)
        override fun sendClipboard() = this@MainActivity.sendClipboard(true)
        override fun requestAccess(feature: String?) = this@MainActivity.requestAccess(feature)
        override fun beginContacts() = permissions.beginContacts()
        override fun chooseFileAccess() = this@MainActivity.chooseFileAccess(false)
        override fun chooseSystemShare() = this@MainActivity.chooseSystemShare()
        override fun chooseRecentFilesFolder() = this@MainActivity.chooseRecentFilesFolder()
        override fun copyDiagnostics() = this@MainActivity.copyDiagnostics()
        override fun resumeConnection() { settings.resume(); startNotice(); render() }
        override fun continuationViews(): List<View> {
            val continuation = permissionContinuation ?: return emptyList()
            return listOf(
                components.caption(UiText.text("Mac의 권한 요청을 이어가려면 이 기능을 켠 뒤 돌아가 주세요. 켜지 않아도 돌아갈 수 있어요.")),
                components.action(UiText.text("권한 요청으로 돌아가기")) { returnToPermissionRequest(continuation) },
            )
        }
    }
    private var fileAccessRequestedForEnable: Boolean
        get() = fileAccess.requestedForEnable
        set(value) { fileAccess.requestedForEnable = value }
    private var allFilesChoicePending: Boolean
        get() = fileAccess.allFilesChoicePending
        set(value) { fileAccess.allFilesChoicePending = value }
    private fun shownAccent(): String = ProductAccent.shown(settings.prefs).code
    private fun needsRebuild(): Boolean = ::shell.isInitialized && builtAccent != shownAccent()
    private val uiRebuild = ProductUiRebuild { recreate() }
    private var screenSettingsNavigationPending = false
    private val handler = Handler(Looper.getMainLooper())
    private var renderQueued = false
    private val queuedRender = Runnable { renderQueued = false; render() }
    private val worker = Executors.newSingleThreadExecutor()
    private var clipboardSendGeneration = 0L
    private var pendingClipboardCapture: Boolean? = null
    private var shownOneTimeState: ClipboardOneTimeState? = null
    private val oneTimeListener: () -> Unit = { handler.post { observeOneTimeSend(); observePhoneFilePickerRequests() } }
    private var filePickerDialog: android.app.AlertDialog? = null
    private var filePickerTicket: String? = null
    private var filePickerPairing: String? = null
    private val clipboardListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (::settings.isInitialized && settings.enabled("clipboard") && !local.androidrelay.companion.clipboard.BackgroundClipboard.isActive) {
            getSystemService(ClipboardManager::class.java).primaryClipDescription?.timestamp
                ?.takeIf { it > 0 }?.let(clipboardOfferOrder::observe)
            content.post { sendClipboard(showFeedback = false) }
        }
    }
    private val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
        if (needsRebuild()) { handler.post { if (!isFinishing && !isDestroyed) uiRebuild.onChanged(builtAccent, shownAccent()) } }
        else if (!renderQueued) { renderQueued = true; handler.post(queuedRender) }
    }
    private var permissionRequestsWaiting = -1
    private var permissionContinuation: local.androidrelay.companion.product.PermissionRequestContinuation? = null
    private val permissionRequestListener: (List<local.androidrelay.companion.permissions.PermissionRequestRecord>) -> Unit = { rows ->
        val continuationEnded = permissionContinuation?.let {
            it.state(rows, local.androidrelay.companion.relay.RelayConfigurationStore.load(this)?.pairingID) !=
                local.androidrelay.companion.product.PermissionRequestContinuation.State.CURRENT
        } == true
        if (continuationEnded) permissionContinuation = null
        val waiting = local.androidrelay.companion.product.PermissionRequestPresentation.waiting(rows).size
        if (waiting != permissionRequestsWaiting || continuationEnded) {
            permissionRequestsWaiting = waiting
            if (shell.showsFeatures) shell.render() else shell.refresh()
        }
    }
    private val tick = object : Runnable {
        override fun run() {
            observeOneTimeSend()
            shell.refresh()
            handler.postDelayed(this, 5_000)
        }
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val finishStartup = ProductStartup.begin(state?.getBoolean("uiRebuild", false) == true,
            restore = { RelayStartupCoordinator.restore(this) }, startNotice = ::startNotice)
        settings = ProductSettings(this)
        local.androidrelay.companion.clipboard.BackgroundClipboard.initialize(this)
        components = ProductComponents(this, ProductTheme(this))
        pages = ProductPages(this, settings, components)
        fileAccess = local.androidrelay.companion.product.ProductFileAccess(this, settings,
            PICK_FILE_TREE, ALL_FILES_ACCESS,
            { RecentShareCatalog.fileAccess(this) == local.androidrelay.companion.sharing.RecentFileAccess.PERMISSION_REQUIRED },
            { FileAccessPresentation.appliesAllFiles(explicitChoice = true, granted = RecentShareCatalog.hasAllFilesAccess()) },
            ::applyAllFilesChoice)
        ProductSignals.install(this)
        permissions = ProductPermissions(this) { render() }
        builtAccent = shownAccent()
        val built = V4Shell(this, settings, shellCallbacks, state?.getString("proposalTrail"))
        shell = built
        content = built.column
        setContentView(built.rootView)
        findViewById<View>(android.R.id.content).requestApplyInsets()
        settings.prefs.registerOnSharedPreferenceChangeListener(listener)
        allFilesChoicePending = state?.getBoolean("allFilesChoicePending", false) ?: false
        permissionContinuation = local.androidrelay.companion.product.PermissionRequestContinuation.read { state?.getString(it) }
        filePickerPairing = state?.getString("filePickerPairing")
        render()
        val paired = runCatching { local.androidrelay.companion.relay.RelayConfigurationStore.loadProfiles(this).isNotEmpty() }.getOrDefault(false)
        val connected = local.androidrelay.companion.relay.RelayRuntimeState.isConnected
        val requiredMissing = permissions.requiredMissing()
        if (!settings.prefs.getBoolean("onboarded", false) && ProductNotice.countsAsOnboarded(paired, requiredMissing)) {
            settings.prefs.edit().putBoolean("onboarded", true).apply()
        }
        if (ProductNotice.firstRunNeeded(settings.prefs.getBoolean("onboarded", false), connected, paired, requiredMissing)) {
            notice(UiText.format(ProductNotice.FIRST_RUN_MESSAGE, local.androidrelay.companion.product.ProductName.app),
                UiText.text(ProductNotice.FIRST_RUN_ACTION)) { permissions.begin() }
        }
        finishStartup.run()
    }

    override fun onResume() {
        super.onResume()
        local.androidrelay.companion.product.v4.V4HelperNotice.takeCardIntent(intent)
        local.androidrelay.companion.product.DoppReminders.takeIntent(intent)
        local.androidrelay.companion.clipboard.BackgroundClipboard.reconcile()
        getSystemService(ClipboardManager::class.java).addPrimaryClipChangedListener(clipboardListener)
        ProductSignals.addListener(oneTimeListener)
        observeOneTimeSend()
        observePhoneFilePickerRequests()
        if (::permissions.isInitialized) {
            permissions.resume()
            local.androidrelay.companion.permissions.PhonePermissionRequests.resume()
            local.androidrelay.companion.permissions.PhonePermissionRequests.addListener(permissionRequestListener)
            shell.resume()
            if (shell.showsMac) render()
            ProductSignals.presentationOpened()
            handler.post(tick)
        }
        if (consumeScreenSettingsIntent() || screenSettingsNavigationPending) {
            screenSettingsNavigationPending = false
            return
        }
        when (intent.action) {
            ACTION_CAPTURE_CLIPBOARD -> {
                intent.action = null
                requestClipboardCapture(explicit = true)
            }
            ACTION_PICK_OUTBOUND_FILE -> {
                intent.action = null
                content.post { pick(false) }
            }
            local.androidrelay.companion.product.ProductPermissionRequestActivity.ACTION_REVEAL_FEATURE ->
                local.androidrelay.companion.product.ProductPermissionRequestActivity.consumeReveal(intent) { continuation ->
                    permissionContinuation = continuation
                    content.post { openTarget(continuation.feature, false) }
                }
        }
        if (::settings.isInitialized && settings.enabled("clipboard") && !local.androidrelay.companion.clipboard.BackgroundClipboard.isActive) {
            requestClipboardCapture(explicit = false)
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) consumeClipboardCapture()
    }

    private fun requestClipboardCapture(explicit: Boolean) {
        pendingClipboardCapture = pendingClipboardCapture == true || explicit
        if (hasWindowFocus()) content.post { consumeClipboardCapture() }
    }

    private fun consumeClipboardCapture() {
        val explicit = pendingClipboardCapture ?: return
        if (!hasWindowFocus() || isFinishing || isDestroyed) return
        pendingClipboardCapture = null
        sendClipboard(showFeedback = explicit)
    }

    override fun onPause() {
        pendingClipboardCapture = null
        local.androidrelay.companion.permissions.PhonePermissionRequests.removeListener(permissionRequestListener)
        getSystemService(ClipboardManager::class.java).removePrimaryClipChangedListener(clipboardListener)
        ProductSignals.removeListener(oneTimeListener)
        handler.removeCallbacks(tick)
        if (::shell.isInitialized) shell.pause()
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (::content.isInitialized) screenSettingsNavigationPending = consumeScreenSettingsIntent()
    }

    private fun consumeScreenSettingsIntent() =
        local.androidrelay.companion.product.ProductAccess.consumeScreenSettings(intent) { feature ->
            content.post { openTarget(feature, false) }
        }

    override fun onDestroy() {
        if (::shell.isInitialized) shell.destroy()
        renderQueued = false
        handler.removeCallbacksAndMessages(null)
        worker.shutdown()
        settings.prefs.unregisterOnSharedPreferenceChangeListener(listener)
        super.onDestroy()
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onBackPressed() {
        if (::shell.isInitialized && shell.onBack()) return
        super.onBackPressed()
    }

    override fun onSaveInstanceState(out: Bundle) {
        out.putBoolean("uiRebuild", uiRebuild.pending)
        if (::shell.isInitialized) shell.save(out)
        out.putBoolean("allFilesChoicePending", allFilesChoicePending)
        out.putString("filePickerPairing", filePickerPairing)
        permissionContinuation?.write { key, value -> out.putString(key, value) }
        super.onSaveInstanceState(out)
    }

    private fun copyDiagnostics() {
        getSystemService(ClipboardManager::class.java).setPrimaryClip(
            ClipData.newPlainText(UiText.text("진단 정보"), pages.diagnostic()),
        )
    }

    private fun render() {
        if (!::shell.isInitialized || isFinishing) return
        handler.removeCallbacks(queuedRender); renderQueued = false
        shell.render()
    }

    private fun returnToPermissionRequest(continuation: local.androidrelay.companion.product.PermissionRequestContinuation) {
        if (permissionContinuation != continuation) return
        permissionContinuation = null
        startActivity(local.androidrelay.companion.product.ProductPermissionRequestActivity.continueIntent(this, continuation))
        render()
    }

    private fun openTarget(target: String, askPermission: Boolean) {
        shell.open(target, askPermission)
    }

    private fun startNotice() {
        if (!settings.connected) return
        if (settings.mobileDataEnabled && RelayStartupCoordinator.restore(this)) {
            stopService(Intent(this, ProductConnectionService::class.java))
            return
        }
        runCatching { startForegroundService(Intent(this, ProductConnectionService::class.java)) }
            .onFailure { notice(UiText.text("알림을 시작하지 못했어요. 권한 설정에서 연결 알림을 허용해 주세요.")) }
    }

    private fun sendClipboard(showFeedback: Boolean = true) {
        if (!showFeedback && ClipboardBridgeStore.currentIsLastFromMac(this)) return
        val clip = getSystemService(ClipboardManager::class.java).primaryClip
        if (ClipboardPrivacy.isSensitive(clip?.description)) {
            if (showFeedback) confirmOneTimeSend(clip?.description?.timestamp ?: 0L)
            return
        }
        val pending = runCatching { PrimaryClipboardCapture.prepare(clip, automatic = !showFeedback) }.getOrElse {
            if (showFeedback) notice(UiText.text("이미지나 텍스트를 복사한 뒤 다시 보내 주세요."))
            return
        }
        val generation = ++clipboardSendGeneration
        val application = applicationContext
        worker.execute {
            val result = runCatching { PrimaryClipboardCapture.publish(application, pending) }
            runOnUiThread {
                if (isFinishing || isDestroyed || generation != clipboardSendGeneration) return@runOnUiThread
                when {
                    result.getOrNull() == false && hasWindowFocus() -> sendClipboard(showFeedback)
                    showFeedback -> notice(when {
                        result.getOrNull() == true -> UiText.text("Mac이 가져가기를 기다리는 중이에요. 10분 뒤 지워져요.")
                        result.getOrNull() == false -> UiText.text("새 클립보드가 복사돼 이전 전송을 취소했어요")
                        else -> UiText.text("클립보드를 준비하지 못했어요. 공유 설정과 이미지 접근을 확인해 주세요.")
                    })
                }
            }
        }
    }

    private fun confirmOneTimeSend(timestamp: Long) {
        android.app.AlertDialog.Builder(this)
            .setTitle(UiText.text("민감한 내용"))
            .setMessage(UiText.text("민감한 내용은 자동 공유하거나 기록에 저장하지 않아요. 이번 한 번만 Mac으로 보낼까요?"))
            .setNegativeButton(UiText.text("취소"), null)
            .setPositiveButton(UiText.text("이번 한 번 보내기")) { _, _ -> sendOnce(timestamp) }
            .show()
    }

    private fun sendOnce(confirmedTimestamp: Long) {
        val clip = getSystemService(ClipboardManager::class.java).primaryClip
        val pending = try {
            if (clip?.description?.timestamp != confirmedTimestamp) {
                throw ClipboardOneTimeRejected(ClipboardOneTimeRejection.CLIPBOARD_CHANGED)
            }
            PrimaryClipboardCapture.prepareOneTime(clip)
        } catch (error: ClipboardOneTimeRejected) {
            toast(ClipboardOneTimePresentation.rejection(error.reason)); return
        }
        val generation = ++clipboardSendGeneration
        val application = applicationContext
        worker.execute {
            val result = runCatching { PrimaryClipboardCapture.publishOneTime(application, pending) }
            runOnUiThread {
                if (isFinishing || isDestroyed || generation != clipboardSendGeneration) return@runOnUiThread
                val message = result.fold({ ClipboardOneTimePresentation.state(it) }, { error ->
                    (error as? ClipboardOneTimeRejected)?.let { ClipboardOneTimePresentation.rejection(it.reason) }
                        ?: UiText.text("복사한 내용을 읽지 못했어요.")
                })
                message?.let(::toast)
                observeOneTimeSend(announce = false)
            }
        }
    }

    private fun observeOneTimeSend(announce: Boolean = true) {
        if (isFinishing || isDestroyed) return
        val current = ClipboardOneTimeOffer.state
        if (current == shownOneTimeState) return
        val finished = ClipboardOneTimePresentation.finished(shownOneTimeState, current)
        shownOneTimeState = current
        if (announce) finished?.let(::toast)
    }

    private fun toast(message: String) = notice(message)

    private fun notice(message: String, action: String? = null, run: (() -> Unit)? = null) {
        shell.snack(message, action, run)
    }

    private fun observePhoneFilePickerRequests() {
        if (isFinishing || isDestroyed) return
        val pending = local.androidrelay.companion.product.PhoneFilePickerRequests.pending()
        val prompt = local.androidrelay.companion.product.PhoneFilePickerPrompt
        if (filePickerTicket != null && !prompt.stillPending(pending, filePickerTicket)) {
            filePickerDialog?.dismiss(); filePickerDialog = null; filePickerTicket = null
        }
        val request = prompt.next(pending, filePickerTicket) ?: return
        filePickerTicket = request.ticket
        filePickerDialog = android.app.AlertDialog.Builder(this)
            .setTitle(UiText.text(prompt.TITLE))
            .setMessage(UiText.text(prompt.MESSAGE))
            .setPositiveButton(UiText.text(prompt.CHOOSE)) { _, _ ->
                val opened = local.androidrelay.companion.product.PhoneFilePickerRequests.approve(request.ticket) {
                    filePickerPairing = it.pairingID
                    pick(false)
                }
                if (!opened) notice(UiText.text(prompt.EXPIRED))
            }
            .setNegativeButton(UiText.text(prompt.DENY)) { _, _ ->
                local.androidrelay.companion.product.PhoneFilePickerRequests.deny(request.ticket)
            }
            .setOnCancelListener { local.androidrelay.companion.product.PhoneFilePickerRequests.deny(request.ticket) }
            .setOnDismissListener {
                if (filePickerTicket == request.ticket) { filePickerTicket = null; filePickerDialog = null }
                handler.post { observePhoneFilePickerRequests() }
            }
            .show()
    }

    @Suppress("DEPRECATION")
    private fun pick(photo: Boolean) {
        startActivityForResult(
            Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(if (photo) "image/*" else "*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true),
            if (photo) PICK_OUTBOUND_PHOTO else PICK_OUTBOUND,
        )
    }

    private fun chooseRecentFilesFolder() {
        fileAccess.chooseRecentFilesFolder()
    }

    private fun requestAccess(feature: String?) {
        local.androidrelay.companion.product.ProductAccess.request(this, feature, settings::enabled,
            permissions::begin, { chooseFileAccess(true) }) { openTarget(it, false) }
    }

    private fun chooseFileAccess(forEnable: Boolean) {
        fileAccess.chooseFileAccess(forEnable)
    }

    private fun applyAllFilesChoice() {
        runCatching { RecentShareCatalog.chooseAllFiles(this) }
            .onSuccess { settings.set("files", true) }
            .onFailure { notice(UiText.text("모든 파일 접근을 확인하지 못했어요. 다시 시도해 주세요.")) }
        fileAccessRequestedForEnable = false
        render()
    }

    private fun chooseSystemShare() {
        startActivityForResult(
            Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType("*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true),
            PICK_SYSTEM_SHARE,
        )
    }

    @Deprecated("Dependency-free activity result adapter")
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        super.onActivityResult(code, result, data)
        if (local.androidrelay.companion.product.v4.V4HelperPick.handles(code)) {
            if (result == RESULT_OK && data != null) local.androidrelay.companion.product.v4.V4HelperPick.picked(data)
            return
        }
        if (code == ALL_FILES_ACCESS) {
            val chosen = allFilesChoicePending
            allFilesChoicePending = false
            if (FileAccessPresentation.appliesAllFiles(chosen, RecentShareCatalog.hasAllFilesAccess())) {
                applyAllFilesChoice()
                return
            }
            if (fileAccessRequestedForEnable && RecentShareCatalog.fileAccess(this) == local.androidrelay.companion.sharing.RecentFileAccess.PERMISSION_REQUIRED) {
                settings.set("files", false)
            }
            fileAccessRequestedForEnable = false
            render()
            return
        }
        val requestedBy = if (code == PICK_OUTBOUND) filePickerPairing.also { filePickerPairing = null } else null
        if (result != RESULT_OK || data == null) {
            if (code == PICK_FILE_TREE && fileAccessRequestedForEnable) settings.set("files", false)
            if (code == PICK_FILE_TREE) fileAccessRequestedForEnable = false
            return
        }
        if (code == PICK_FILE_TREE) {
            val uri = data.data ?: return
            runCatching { RecentShareCatalog.saveFileTree(this, uri, data.flags) }
                .onSuccess {
                    settings.set("files", true)
                    val writable = contentResolver.persistedUriPermissions.any { it.uri == uri && it.isWritePermission }
                    notice(if (writable) UiText.text("선택한 폴더와 하위 폴더에 Mac에서 파일을 저장하고 폴더를 만들 수 있어요.")
                        else UiText.text("선택한 폴더는 Mac에서 읽기만 할 수 있어요."))
                }
                .onFailure { notice(UiText.text("이 폴더의 읽기 권한을 유지하지 못했어요. 다른 폴더를 선택해 주세요.")) }
            fileAccessRequestedForEnable = false
            render()
            return
        }
        val values: List<Uri> = data.clipData?.let { clips ->
            (0 until clips.itemCount).map { clips.getItemAt(it).uri }
        } ?: listOfNotNull(data.data)
        if (code == PICK_SYSTEM_SHARE) {
            if (values.isEmpty()) return
            val share = Intent(if (values.size == 1) Intent.ACTION_SEND else Intent.ACTION_SEND_MULTIPLE)
                .setType(if (values.size == 1) contentResolver.getType(values[0]) ?: "*/*" else "*/*")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            if (values.size == 1) share.putExtra(Intent.EXTRA_STREAM, values[0])
            else share.putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(values))
            share.clipData = data.clipData ?: ClipData.newUri(contentResolver, UiText.text("공유 파일"), values[0]).also { clip ->
                values.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
            }
            startActivity(Intent.createChooser(share, UiText.text("시스템 공유로 보내기")))
            return
        }
        if (code != PICK_OUTBOUND && code != PICK_OUTBOUND_PHOTO) return
        if (!local.androidrelay.companion.product.PhoneFilePickerPrompt.mayStage(requestedBy,
                { runCatching { local.androidrelay.companion.relay.RelayConfigurationStore.loadPairing(this, it) != null }.getOrDefault(false) },
                settings.allows(local.androidrelay.companion.sharing.SharingPreferences.FILES))) {
            notice(UiText.text(local.androidrelay.companion.product.PhoneFilePickerPrompt.CHANGED))
            return
        }
        val feature = if (code == PICK_OUTBOUND_PHOTO) "photos" else local.androidrelay.companion.sharing.SharingPreferences.FILES
        if (feature == "photos" && !settings.allows("photos")) {
            val denied = local.androidrelay.companion.sharing.ShareFileProblems.classify(
                local.androidrelay.companion.sharing.SharingDisabledException(), null)
            notice(local.androidrelay.companion.sharing.ShareFileProblems.message(denied))
            return
        }
        worker.execute {
            var problem: local.androidrelay.companion.sharing.ShareFileProblem? = null
            values.distinct().forEach { uri ->
                runCatching { OutgoingFileStore(applicationContext).stage(uri, feature = feature) }.onFailure { error ->
                    if (problem == null) problem = local.androidrelay.companion.sharing.ShareFileProblems.classify(error, displayName(uri))
                }
            }
            handler.post {
                val failure = problem
                if (!isDestroyed) notice(
                    if (failure != null) local.androidrelay.companion.sharing.ShareFileProblems.message(failure)
                    else UiText.text("Mac 저장 폴더로 보내요."))
            }
        }
    }

    private fun displayName(uri: Uri): String? = runCatching {
        contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull()

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        this.permissions.onRequestPermissionsResult(code)
        shell.refresh()
    }

    companion object {
        private const val PICK_OUTBOUND = 911
        private const val PICK_FILE_TREE = 912
        private const val PICK_SYSTEM_SHARE = 913
        private const val ALL_FILES_ACCESS = 914
        private const val PICK_OUTBOUND_PHOTO = 915
        const val ACTION_CAPTURE_CLIPBOARD = "local.androidrelay.action.CAPTURE_CLIPBOARD"
        const val ACTION_PICK_OUTBOUND_FILE = "local.androidrelay.action.PICK_OUTBOUND_FILE"
        const val ACTION_OPEN_SCREEN_SETTINGS = local.androidrelay.companion.product.ProductAccess.SCREEN_SETTINGS_ACTION
    }
}
