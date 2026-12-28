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
import local.androidrelay.companion.product.ProductFileAccess
import local.androidrelay.companion.product.ProductFindPhone
import local.androidrelay.companion.product.ProductPermissions
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductAccent
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductNotice
import local.androidrelay.companion.product.ProductStartup
import local.androidrelay.companion.product.ProductTheme
import local.androidrelay.companion.product.ProductUiRebuild
import local.androidrelay.companion.product.ProductUiShell
import local.androidrelay.companion.product.UiShellCallbacks
import local.androidrelay.companion.product.v4.V4FeatureAccess
import local.androidrelay.companion.product.v4.V4Shell
import local.androidrelay.companion.clipboard.clipboardOfferOrder
import local.androidrelay.companion.product.clips.ClipboardActivity
import local.androidrelay.companion.product.clips.ClipboardSender
import local.androidrelay.companion.product.send.FileSendActivity
import local.androidrelay.companion.product.send.FolderChoice
import local.androidrelay.companion.product.send.PhotoSendActivity
import local.androidrelay.companion.relay.RelayStartupCoordinator
import local.androidrelay.companion.sharing.RecentShareCatalog

class MainActivity : local.androidrelay.companion.LocalizedActivity() {
    private lateinit var settings: ProductSettings
    private lateinit var components: ProductComponents
    private lateinit var content: LinearLayout
    private lateinit var permissions: ProductPermissions
    private lateinit var fileAccess: local.androidrelay.companion.product.ProductFileAccess
    private lateinit var shell: ProductUiShell
    private var builtAccent: String = ""
    private val shellCallbacks = object : UiShellCallbacks {
        override fun pick(photo: Boolean) = this@MainActivity.pick(photo, null)
        override fun sendClipboard(asked: Boolean) = startActivity(ClipboardActivity.intent(this@MainActivity, asked))
        override fun requestAccess(feature: String?, enabling: Boolean) = this@MainActivity.requestAccess(feature, enabling)
        override fun beginContacts() = permissions.beginContacts(announce = true)
        override fun beginBluetooth() = permissions.beginBluetooth()
        override fun beginConnectionNotice() = permissions.beginConnectionNotice()
        override fun askMorePhotos() = ProductPermissions.askMorePhotos(this@MainActivity)
        override fun chooseFileAccess() = this@MainActivity.chooseFileAccess(false)
        override fun chooseSystemShare() = this@MainActivity.chooseSystemShare()
        override fun chooseRecentFilesFolder() = this@MainActivity.chooseRecentFilesFolder()
        override fun copyDiagnostics(words: String) = this@MainActivity.copyDiagnostics(words)
        override fun resumeConnection() { settings.resume(); startNotice(); refresh() }
        override fun continuationViews(): List<View> {
            val continuation = permissionContinuation ?: return emptyList()
            return listOf(
                components.caption(UiText.text("Mac의 권한 요청을 이어가려면 이 기능을 켠 뒤 돌아가 주세요. 켜지 않아도 돌아갈 수 있어요.")),
                components.mainButton(UiText.text("권한 요청으로 돌아가기")) { returnToPermissionRequest(continuation) },
            )
        }
    }
    private var fileAccessRequestedForEnable: Boolean
        get() = fileAccess.requestedForEnable
        set(value) { fileAccess.requestedForEnable = value }
    private var allFilesChoicePending: Boolean
        get() = fileAccess.allFilesChoicePending
        set(value) { fileAccess.allFilesChoicePending = value }
    private fun shownAccent(): String = ProductAccent.current(settings.prefs).code
    private fun needsRebuild(): Boolean = ::shell.isInitialized && builtAccent != shownAccent()
    private val uiRebuild = ProductUiRebuild { recreate() }
    private var screenSettingsNavigationPending = false
    private val handler = Handler(Looper.getMainLooper())
    private var refreshQueued = false
    private val queuedRefresh = Runnable { refreshQueued = false; refresh() }
    private val clipboardSender by lazy { ClipboardSender(this, components) { notice(it) } }
    private var pendingClipboardCapture: Boolean? = null
    private val oneTimeListener: () -> Unit = { handler.post { clipboardSender.observe(); observePhoneFilePickerRequests(); showFindPhone() } }
    private var filePickerDialog: android.app.Dialog? = null
    private var filePickerTicket: String? = null
    private val clipboardListener = ClipboardManager.OnPrimaryClipChangedListener {
        if (::settings.isInitialized && settings.enabled("clipboard") && !local.androidrelay.companion.clipboard.BackgroundClipboard.isActive) {
            getSystemService(ClipboardManager::class.java).primaryClipDescription?.timestamp
                ?.takeIf { it > 0 }?.let(clipboardOfferOrder::observe)
            content.post { clipboardSender.send(explicit = false) }
        }
    }
    private val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
        if (needsRebuild()) { handler.post { if (!isFinishing && !isDestroyed) uiRebuild.onChanged(builtAccent, shownAccent()) } }
        else if (!refreshQueued) { refreshQueued = true; handler.post(queuedRefresh) }
    }
    private var permissionRequestsWaiting = -1
    private val permissionFront = local.androidrelay.companion.product.PermissionRequestFront(this)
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
            if (continuationEnded && shell.showsFeatures) shell.render() else shell.refresh()
        }
    }
    private val tick = object : Runnable {
        override fun run() {
            clipboardSender.observe()
            if (filePickerDialog != null) observePhoneFilePickerRequests()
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
        fileAccess = local.androidrelay.companion.product.ProductFileAccess(this, settings,
            PICK_FILE_TREE, ALL_FILES_ACCESS,
            { RecentShareCatalog.fileAccess(this) == local.androidrelay.companion.sharing.RecentFileAccess.PERMISSION_REQUIRED },
            { FileAccessPresentation.appliesAllFiles(explicitChoice = true, granted = RecentShareCatalog.hasAllFilesAccess()) },
            ::applyAllFilesChoice) { notice(it); refresh() }
        ProductSignals.install(this)
        permissions = ProductPermissions(this) { refresh() }.apply { askFiles = ::askFiles; restore(state) }
        builtAccent = shownAccent()
        val built = V4Shell(this, settings, shellCallbacks, state)
        shell = built
        content = built.column
        setContentView(built.rootView)
        findViewById<View>(android.R.id.content).requestApplyInsets()
        settings.prefs.registerOnSharedPreferenceChangeListener(listener)
        allFilesChoicePending = state?.getBoolean("allFilesChoicePending", false) ?: false
        fileAccessRequestedForEnable = state?.getBoolean("fileAccessRequestedForEnable", false) ?: false
        permissionContinuation = local.androidrelay.companion.product.PermissionRequestContinuation.read { state?.getString(it) }
        render()
        if (state?.containsKey("fileScopeChoice") == true) chooseFileAccess(state.getBoolean("fileScopeChoice"))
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
        clipboardSender.observe()
        observePhoneFilePickerRequests()
        showFindPhone()
        if (::permissions.isInitialized) {
            permissions.resume()
            local.androidrelay.companion.permissions.PhonePermissionRequests.resume()
            local.androidrelay.companion.permissions.PhonePermissionRequests.addListener(permissionRequestListener)
            permissionFront.resume()
            shell.resume()
            ProductSignals.presentationOpened()
            handler.post(tick)
        }
        if (consumeScreenSettingsIntent() || screenSettingsNavigationPending) {
            screenSettingsNavigationPending = false
            return
        }
        when (intent.action) {
            ACTION_FIND_MAC -> {
                intent.action = null
                openTarget("v4.find", false)
            }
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
        clipboardSender.send(explicit)
    }

    private fun showFindPhone() {
        if (ProductFindPhone.alerting) startActivity(FindPhoneActivity.showing(this))
    }

    override fun onPause() {
        pendingClipboardCapture = null
        permissionFront.pause()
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
        handler.removeCallbacksAndMessages(null)
        clipboardSender.close()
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
        if (::permissions.isInitialized) permissions.save(out)
        if (::shell.isInitialized) shell.save(out)
        out.putBoolean("allFilesChoicePending", allFilesChoicePending)
        out.putBoolean("fileAccessRequestedForEnable", fileAccessRequestedForEnable)
        fileAccess.choosingForEnable?.let { out.putBoolean("fileScopeChoice", it) }
        permissionContinuation?.write { key, value -> out.putString(key, value) }
        super.onSaveInstanceState(out)
    }

    private fun copyDiagnostics(words: String) {
        getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(UiText.text("진단 정보"), words))
    }

    private fun render() {
        if (!::shell.isInitialized || isFinishing) return
        shell.render()
    }

    private fun refresh() {
        if (!::shell.isInitialized || isFinishing) return
        shell.refresh()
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
        if (RelayStartupCoordinator.serviceMode(this, settings.connected, settings.connectionEnabled, settings.mobileDataEnabled) !=
            RelayStartupCoordinator.StartupMode.LOCAL) return
        runCatching { startForegroundService(Intent(this, ProductConnectionService::class.java)) }
            .onFailure { notice(UiText.text("알림을 표시하지 못했어요. 권한 설정에서 연결 알림을 허용해 주세요.")) }
    }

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
        filePickerDialog = components.confirm(UiText.text(prompt.TITLE), UiText.text(prompt.MESSAGE),
            effect = UiText.text(prompt.CHOOSE), cancel = UiText.text(prompt.DENY), onCancel = {
                local.androidrelay.companion.product.PhoneFilePickerRequests.deny(request.ticket)
            }) {
            val opened = local.androidrelay.companion.product.PhoneFilePickerRequests.approve(request.ticket) {
                pick(false, requestedBy = it.pairingID)
            }
            if (!opened) notice(UiText.text(prompt.EXPIRED))
        }.also { dialog ->
            dialog.setOnDismissListener {
                if (filePickerTicket == request.ticket) { filePickerTicket = null; filePickerDialog = null }
                handler.post { observePhoneFilePickerRequests() }
            }
        }
    }

    private fun pick(photo: Boolean, requestedBy: String? = null) =
        startActivity(if (photo) PhotoSendActivity.intent(this) else FileSendActivity.intent(this, requestedBy))

    private fun chooseRecentFilesFolder() {
        fileAccess.chooseRecentFilesFolder()
    }

    private fun requestAccess(feature: String?, enabling: Boolean) {
        local.androidrelay.companion.product.ProductAccess.request(this, feature, { settings.enabled(it) || shell.shows(it) },
            permissions::begin, { chooseFileAccess(enabling) }) { openTarget(it, false) }
    }

    private fun askFiles(): Boolean {
        val missing = "files" in V4FeatureAccess(this, settings).missing()
        if (missing) chooseFileAccess(false)
        return missing
    }

    private fun chooseFileAccess(forEnable: Boolean) {
        fileAccess.chooseFileAccess(forEnable)
    }

    private fun applyAllFilesChoice() {
        runCatching { RecentShareCatalog.chooseAllFiles(this) }
            .onSuccess { ProductFileAccess.saveChoice(true, settings::set)?.let { notice(it) } }
            .onFailure { notice(UiText.text("모든 파일 접근을 확인하지 못했어요. 다시 시도해 주세요.")) }
        fileAccessRequestedForEnable = false
        refresh()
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
        if (code == local.androidrelay.companion.product.ProductConnectGuideActivity.CHECK_PERMISSIONS) {
            if (result == RESULT_OK) askFiles()
            return
        }
        if (code == local.androidrelay.companion.product.v4.MacFindSheet.PICK_SOUND) {
            if (::shell.isInitialized) shell.findSoundPicked(data?.data?.takeIf { result == RESULT_OK })
            return
        }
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
            fileAccess.cancelled()
            fileAccessRequestedForEnable = false
            refresh()
            return
        }
        if (result != RESULT_OK || data == null) {
            if (code == PICK_FILE_TREE) {
                fileAccess.cancelled()
                fileAccessRequestedForEnable = false
            }
            return
        }
        if (code == PICK_FILE_TREE) {
            notice(FolderChoice.take(this, settings, data) ?: return)
            fileAccessRequestedForEnable = false
            refresh()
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
            startActivity(Intent.createChooser(share, UiText.text("다른 앱으로 공유하기")))
            return
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        this.permissions.onRequestPermissionsResult(code)
        shell.refresh()
    }

    companion object {
        private const val PICK_FILE_TREE = 912
        private const val PICK_SYSTEM_SHARE = 913
        private const val ALL_FILES_ACCESS = 914
        const val ACTION_FIND_MAC = "local.androidrelay.action.FIND_MAC"
        const val ACTION_CAPTURE_CLIPBOARD = "local.androidrelay.action.CAPTURE_CLIPBOARD"
        const val ACTION_PICK_OUTBOUND_FILE = "local.androidrelay.action.PICK_OUTBOUND_FILE"
        const val ACTION_OPEN_SCREEN_SETTINGS = local.androidrelay.companion.product.ProductAccess.SCREEN_SETTINGS_ACTION
    }
}
