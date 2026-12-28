package local.androidrelay.companion.product.send

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.provider.DocumentsContract
import android.provider.Settings
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.LinearLayout
import android.widget.ListView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductCell
import local.androidrelay.companion.product.ProductCrumbs
import local.androidrelay.companion.product.ProductGlyphView
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductSize
import local.androidrelay.companion.product.v4.V4Connection.WaitingFiles
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayExecution
import local.androidrelay.companion.relay.RelaySignalCoalescer
import local.androidrelay.companion.sharing.OutgoingFileStore
import local.androidrelay.companion.sharing.PhoneVolumes
import local.androidrelay.companion.sharing.RecentFolderFailure
import local.androidrelay.companion.sharing.RecentShareCatalog
import java.time.LocalDate
import java.time.ZoneId
import java.util.concurrent.Executor
import java.util.concurrent.Executors

class FileSendActivity : SendActivity() {
    override val photos = false
    private enum class Source { ALL, CHOSEN, NONE }
    private data class Place(val row: Int, val top: Int) {
        fun save(out: Bundle) {
            out.putInt("fileRow", row)
            out.putInt("fileTop", top)
        }

        companion object {
            fun read(saved: Bundle) = if (saved.containsKey("fileRow")) Place(saved.getInt("fileRow"), saved.getInt("fileTop")) else null
        }
    }

    private val reader = Executors.newSingleThreadExecutor()
    private val waitingTasks = WaitingFileTasks(reader, ::readWaiting)
    private val order = PickOrder<String>()
    private val places = HashMap<String, Place>()
    private val lines = Lines()
    private lateinit var list: ListView
    private lateinit var header: LinearLayout
    private lateinit var state: LinearLayout
    private lateinit var crumbs: ProductCrumbs
    private var all = false
    private var path = ""
    private var entries: List<FileEntry> = emptyList()
    private var loaded: String? = null
    private var readError: String? = null
    private var waiting: WaitingFiles? = null
    private var reading: CancellationSignal? = null
    private val byDate get() = settings.prefs.getBoolean(BY_DATE, false)
    private val here get() = if (all) "/$path" else path
    private val transfers: () -> Unit = { handler.post { if (!isDestroyed) waitingTasks.refresh(all) } }
    private val volumesChanged = { matchSelection(); load() }

    override fun onCreate(savedInstanceState: Bundle?) {
        savedInstanceState?.let {
            all = it.getBoolean(ALL)
            path = it.getString(PATH).orEmpty()
            Place.read(it)?.let { place -> places[here] = place }
            order.replace(it.getStringArrayList(CHOSEN).orEmpty())
        }
        super.onCreate(savedInstanceState)
    }

    override fun build(page: ProductPage) {
        crumbs = ui.crumbs()
        state = ui.column()
        header = ui.column().apply {
            if (Build.VERSION.SDK_INT >= 30) addView(ui.tabs(listOf(UiText.text("최근 파일"), UiText.text("모든 파일")), if (all) 1 else 0) { open(it == 1, "") },
                LinearLayout.LayoutParams(-1, -2))
            addView(crumbs, LinearLayout.LayoutParams(-1, -2).apply { topMargin = theme.dp(6) })
            addView(state, LinearLayout.LayoutParams(-1, -2))
        }
        list = ListView(this).apply {
            divider = null
            selector = getDrawable(android.R.color.transparent)
            setPadding(0, 0, 0, theme.dp(24))
            addHeaderView(header, null, false)
            adapter = lines
        }
        page.list(list, limited = true)
    }

    override fun onSaveInstanceState(out: Bundle) {
        out.putBoolean(ALL, all)
        out.putString(PATH, path)
        out.putStringArrayList(CHOSEN, ArrayList(order.all))
        currentPlace()?.save(out)
        super.onSaveInstanceState(out)
    }

    override fun onResume() {
        super.onResume()
        matchSelection()
        ProductSignals.addTransferListener(transfers)
        ProductSignals.addVolumeListener(volumesChanged)
        waitingTasks.refresh(all)
    }

    override fun onPause() {
        ProductSignals.removeVolumeListener(volumesChanged)
        ProductSignals.removeTransferListener(transfers)
        super.onPause()
    }

    override fun onDestroy() {
        reading?.cancel()
        reader.shutdownNow()
        super.onDestroy()
    }

    override val chosenCount get() = order.size
    override fun chosen(): List<Uri> = order.all.map(Uri::parse)

    override fun cards(uris: List<Uri>) = uris.map { uri -> flight.file(entries.firstOrNull { it.key == uri.toString() }?.name ?: uri.lastPathSegment.orEmpty().substringAfterLast('/')) }

    override fun clear() {
        order.clear()
        lines.notifyDataSetChanged()
    }

    private fun matchSelection() {
        if (order.size == 0) return
        val old = order.all
        val current = selection(old)
        if (old == current) return
        order.replace(current)
        lines.notifyDataSetChanged()
        showFoot()
    }

    private fun selection(keys: List<String>): List<String> {
        val allFiles = RecentShareCatalog.hasAllFilesAccess()
        if (keys.none { "/tree/" in it || !allFiles && it.startsWith("file:") }) return keys
        val tree = RecentShareCatalog.fileTree(this)
        val treeId = tree?.takeIf { it.authority == "com.android.externalstorage.documents" }?.let(DocumentsContract::getTreeDocumentId)
        val volumes by lazy { PhoneVolumes.forPaths(applicationContext) }
        return PhoneFiles.selection(keys, tree?.toString(), allFiles, document = { key ->
            val path = Uri.parse(key).path
            if (tree == null || treeId == null || path == null) null else PhoneFiles.documentId(volumes, treeId, path)?.let {
                DocumentsContract.buildDocumentUriUsingTree(tree, it).toString()
            }
        }) { path -> treeId?.let { volumes.documentRoot(it) }?.let { Uri.fromFile(java.io.File(it, path)).toString() } }
    }

    override fun keep(items: List<Uri>) {
        order.replace(selection(items.map(Uri::toString)))
        lines.notifyDataSetChanged()
    }

    override fun back() {
        if (path.isNotEmpty()) open(all, path.substringBeforeLast('/', "")) else finish()
    }

    private fun currentPlace() = if (loaded == here && list.childCount > 0)
        Place(list.firstVisiblePosition, list.getChildAt(0).top - list.paddingTop) else places[here]

    private fun open(all: Boolean, path: String) {
        currentPlace()?.let { places[here] = it }
        if (this.all != all) waitingTasks.refresh(all)
        this.all = all
        this.path = path
        entries = emptyList()
        loaded = null
        lines.notifyDataSetChanged()
        load()
    }

    private fun source() = when {
        RecentShareCatalog.hasAllFilesAccess() -> Source.ALL
        !all && RecentShareCatalog.hasFileTree(this) -> Source.CHOSEN
        else -> Source.NONE
    }

    override fun load() {
        reading?.cancel()
        val source = source()
        if (!all && source != Source.CHOSEN) path = ""
        val browse = all && source == Source.ALL || source == Source.CHOSEN && path.isNotEmpty()
        crumbs.visibility = if (browse) View.VISIBLE else View.GONE
        state.layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = if (browse || Build.VERSION.SDK_INT < 30) theme.dp(2) else theme.dp(16) }
        if (browse) crumbs.show(listOf(UiText.text(if (all) "내 폰" else "선택한 폴더")) + path.split('/').filter(String::isNotEmpty)) { at ->
            open(all, path.split('/').take(at).joinToString("/"))
        }
        if (source == Source.NONE) {
            entries = emptyList()
            loaded = here
            show()
            return
        }
        val cancel = CancellationSignal()
        reading = cancel
        val target = here
        val folder = path
        val dated = byDate
        val browsing = all
        if (loaded != target) show()
        reader.execute {
            val volumes by lazy { PhoneVolumes.of(applicationContext) }
            val read = runCatching {
                when {
                    browsing -> PhoneFiles.browse(volumes, folder, dated, { Uri.fromFile(it).toString() }, cancel::throwIfCanceled)
                    source == Source.ALL -> PhoneFiles.recent(applicationContext, cancel)
                    else -> PhoneFiles.chosen(applicationContext, folder)
                }
            }
            handler.post { if (!cancel.isCanceled && !isDestroyed) take(target, read) }
            if (!browsing || read.getOrNull()?.any { it.folder } != true) return@execute
            val counted = read.getOrThrow().map { if (it.folder && !cancel.isCanceled) PhoneFiles.inside(volumes, folder, it) else it }
            handler.post {
                if (cancel.isCanceled || isDestroyed) return@post
                entries = counted
                lines.notifyDataSetChanged()
            }
        }
    }

    private fun take(target: String, read: Result<List<FileEntry>>) {
        val first = loaded != target
        loaded = target
        entries = read.getOrDefault(emptyList())
        readError = read.exceptionOrNull()?.let(::words)
        show()
        if (first) places[target]?.let { list.setSelectionFromTop(it.row, it.top) } ?: list.setSelection(0)
    }

    private fun show() {
        val error = readError
        lines.notifyDataSetChanged()
        state.removeAllViews()
        if (!all) waiting?.let { files -> put(ui.panel(ui.row(
            files.label(), UiText.text("연결되면 보내요"),
            ui.smallButton(UiText.text("취소")) { withdraw(files) }))) }
        val ready = loaded == here
        when {
            source() == Source.NONE && all -> put(ui.ask(UiText.text("파일 접근을 허용해 주세요"),
                UiText.text(if (widens()) "허용하면 폰의 모든 폴더를 여기와 Mac에서 볼 수 있어요." else "허용하면 폰의 모든 폴더를 여기서 볼 수 있어요."),
                UiText.text("허용")) { allow() })
            source() == Source.NONE -> put(ui.ask(UiText.text("최근 파일을 볼 폴더를 골라 주세요"),
                UiText.text("고른 폴더와 그 안의 폴더는 Mac에서도 볼 수 있어요."), UiText.text("폴더 고르기")) { chooseFolder() })
            !ready -> put(ui.empty(UiText.text("파일을 불러오고 있어요")))
            error != null -> put(ui.panel(ui.messageRow(error, UiText.text("다시 시도")) { load() }))
            entries.isEmpty() -> put(ui.empty(UiText.text(if (all || path.isNotEmpty()) "빈 폴더예요" else "최근 파일이 없어요")))
        }
    }

    private fun put(view: View) = state.addView(view, LinearLayout.LayoutParams(-1, -2).apply {
        marginStart = theme.dp(theme.gutter)
        marginEnd = theme.dp(theme.gutter)
        bottomMargin = theme.dp(14)
    })

    private fun words(failure: Throwable) = UiText.text(when ((failure as? RecentFolderFailure)?.reason) {
        RecentFolderFailure.Reason.PERMISSION_LOST -> "이 폴더를 볼 권한이 없어요"
        RecentFolderFailure.Reason.FOLDER_MISSING -> "폴더가 없어졌어요"
        else -> "파일을 불러오지 못했어요"
    })

    private fun widens() = settings.enabled("files") && RecentShareCatalog.chosenScope(this) == null && !RecentShareCatalog.hasRememberedFolder(this)

    private fun allow() {
        if (Build.VERSION.SDK_INT < 30) return
        val own = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName"))
        runCatching { startActivity(if (own.resolveActivity(packageManager) != null) own else Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)) }
            .onFailure { say(UiText.text("허용하는 화면을 열지 못했어요")) }
    }

    @Suppress("DEPRECATION")
    private fun chooseFolder() {
        runCatching {
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION), FOLDER)
        }.onFailure { say(UiText.text("고르는 화면을 열지 못했어요")) }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        super.onActivityResult(code, result, data)
        if (code != FOLDER || result != RESULT_OK || data == null) return
        FolderChoice.take(this, settings, data)?.let { say(it) }
        path = ""
        loaded = null
        entries = emptyList()
    }

    private fun withdraw(files: WaitingFiles) {
        waitingTasks.withdraw(applicationContext, files) { result ->
            handler.post {
                if (isDestroyed) return@post
                if (result.isFailure) say(UiText.text("취소하지 못했어요. 다시 시도해 주세요."))
                waitingTasks.refresh(all)
            }
        }
    }

    private fun readWaiting() {
        val next = runCatching {
            val mac = RelayConfigurationStore.primaryPairingID(this) ?: return@runCatching null
            val store = OutgoingFileStore(applicationContext)
            WaitingFiles(store.owner(mac)?.let(store::waiting).orEmpty(), Sending.left(mac)).takeIf { it.ids.size + it.left > 0 }
        }.getOrNull()
        handler.post {
            if (isDestroyed || next == waiting) return@post
            waiting = next
            if (!all && loaded == here) show()
        }
    }

    override fun menu(anchor: View) {
        val choices = ArrayList<Pair<String, () -> Unit>>()
        if (all && source() == Source.ALL) choices += UiText.text(if (byDate) "이름순으로 보기" else "날짜순으로 보기") to {
            settings.prefs.edit().putBoolean(BY_DATE, !byDate).apply()
            load()
        }
        if (!all && source() == Source.CHOSEN) choices += UiText.text("폴더 바꾸기") to ::chooseFolder
        choices += UiText.text("다른 곳에서 고르기") to { pickElsewhere() }
        choices += settingsChoice()
        ui.menu(anchor, *choices.toTypedArray())
    }

    private inner class Lines : BaseAdapter() {
        override fun getCount() = entries.size
        override fun getItem(position: Int) = entries[position]
        override fun getItemId(position: Int) = position.toLong()
        override fun getViewTypeCount() = 2
        override fun getItemViewType(position: Int) = if (entries[position].folder) 0 else 1
        override fun areAllItemsEnabled() = false
        override fun isEnabled(position: Int) = false

        override fun getView(position: Int, reused: View?, parent: ViewGroup): View {
            val entry = entries[position]
            val cell = reused as? ProductCell ?: cell(entry.folder)
            cell.row.tag = entry
            cell.row.title.text = entry.name
            cell.row.showDetail(caption(entry))
            if (!entry.folder) cell.row.showPicked(order.place(entry.key) > 0)
            cell.place(position, entries.size)
            return cell
        }

        private fun caption(entry: FileEntry): String {
            if (entry.folder) return entry.inside?.let { UiText.text("{0}개", "inside").replace("{0}", it.toString()) } ?: " "
            val day = java.time.Instant.ofEpochMilli(entry.modified).atZone(ZoneId.systemDefault()).toLocalDate()
            return UiText.format("{0}, {1}", ProductSize.text(entry.size),
                SendWords.day(day, LocalDate.now(), resources.configuration.locales[0]))
        }

        private fun cell(folder: Boolean): ProductCell {
            val picture = ProductGlyphView(this@FileSendActivity, if (folder) "folder" else "file", if (folder) theme.link else theme.secondary).apply {
                layoutParams = LinearLayout.LayoutParams(theme.dp(24), theme.dp(24))
            }
            lateinit var cell: ProductCell
            val tap = { (cell.row.tag as? FileEntry)?.let(::tap); Unit }
            cell = ui.cell(if (folder) ui.row("", " ", leading = picture, action = tap) else ui.pickRow("", " ", picture, tap))
            return cell
        }
    }

    private fun tap(entry: FileEntry) {
        if (entry.folder) {
            open(all, listOf(path, entry.name).filter(String::isNotEmpty).joinToString("/"))
            return
        }
        order.toggle(entry.key)
        lines.notifyDataSetChanged()
        showFoot()
    }

    companion object {
        private const val ALL = "all"
        private const val PATH = "path"
        private const val CHOSEN = "chosen"
        private const val BY_DATE = "sendFilesByDate"
        private const val FOLDER = 923

        fun intent(activity: Activity, requestedBy: String? = null): Intent =
            Intent(activity, FileSendActivity::class.java).putExtra(REQUESTED_BY, requestedBy)
    }
}

internal class WaitingFileTasks(reader: Executor, read: () -> Unit) {
    private val pending = RelaySignalCoalescer(0, { task, _ -> reader.execute(task); true }, {}, read)

    fun refresh(all: Boolean) {
        if (!all) pending.signal()
    }

    fun withdraw(app: Context, files: WaitingFiles, done: (Result<Unit>) -> Unit) {
        RelayExecution.inbound.execute { done(runCatching { files.withdraw(OutgoingFileStore(app)) }) }
    }
}
