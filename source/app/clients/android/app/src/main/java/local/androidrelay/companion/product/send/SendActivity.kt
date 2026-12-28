package local.androidrelay.companion.product.send

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.PhoneFilePickerPrompt
import local.androidrelay.companion.product.ProductAccess
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.ProductPermissions
import local.androidrelay.companion.product.ProductSendScene
import local.androidrelay.companion.product.ProductSending
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.v4.V4PhotoBatches
import local.androidrelay.companion.product.v4.V4SendResults
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.sharing.ShareFilePreparation
import local.androidrelay.companion.sharing.SharePausedNotice
import local.androidrelay.companion.sharing.SharingPreferences

abstract class SendActivity : LocalizedActivity() {
    internal abstract val photos: Boolean
    internal val ui by lazy { ProductComponents(this) }
    internal val theme get() = ui.theme
    internal val settings by lazy { ProductSettings(this) }
    internal val permissions by lazy { ProductPermissions(this) { load() } }
    internal lateinit var page: ProductPage
        private set
    internal val handler = Handler(Looper.getMainLooper())
    private lateinit var results: V4SendResults
    internal lateinit var flight: SendFlight
        private set
    private var submitted = LinkedHashSet<String>()
    private val idle get() = submitted.isEmpty() && chosenCount == 0
    private var mac: String? = null
    private lateinit var foot: View
    private lateinit var choose: LinearLayout
    private lateinit var go: TextView
    private lateinit var sending: ProductSending
    private val requestedBy get() = intent.getStringExtra(REQUESTED_BY)
    private val feature get() = if (photos) V4PhotoBatches.PHOTOS else SharingPreferences.FILES
    private val batch: () -> Unit = { showFoot() }
    private val newDay = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = load()
    }
    private val progress = object : Runnable {
        override fun run() {
            val now = V4PhotoBatches.progress(mac)
            sending.visibility = if (now != null) View.VISIBLE else View.GONE
            if (now == null) return
            val linked = ShareFilePreparation.connected(mac)
            sending.show(now.message(linked), now.share)
            handler.postDelayed(this, if (now.preparing) TICK_MS else SLOW_TICK_MS)
        }
    }

    internal abstract val chosenCount: Int
    internal abstract fun chosen(): List<Uri>
    internal abstract fun cards(uris: List<Uri>): List<Bitmap?>
    internal abstract fun clear()
    internal abstract fun keep(items: List<Uri>)
    internal open fun restore(items: List<Uri>) = keep((chosen() + items).distinct())
    internal abstract fun load()
    internal abstract fun build(page: ProductPage)
    internal abstract fun menu(anchor: View)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        @Suppress("DEPRECATION", "UNCHECKED_CAST")
        (lastNonConfigurationInstance as? LinkedHashSet<String>)?.let { submitted = it }
        flight = SendFlight(this, ui)
        lateinit var more: View
        more = ui.iconButton("more", UiText.text("더 보기")) { menu(more) }
        page = ui.page(UiText.text(if (photos) "사진 보내기" else "파일 보내기"), listOf(more)) { back() }
        go = ui.mainButton("") { send(chosen()) }
        choose = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(go, LinearLayout.LayoutParams(0, -2, 1f))
            layoutParams = LinearLayout.LayoutParams(-1, -2).apply { marginEnd = -theme.dp(12) }
            addView(ui.iconButton("close", UiText.text("고른 것 풀기")) { clear(); showFoot() }, LinearLayout.LayoutParams(theme.dp(48), theme.dp(48)).apply { marginStart = theme.dp(8) })
        }
        sending = ui.sending {
            submitted.clear()
            V4PhotoBatches.cancelAll(mac)
        }
        foot = page.foot(choose, sending)
        results = V4SendResults(this, ::say, submitted, leave = { done ->
            val close = done.summary.failed.isEmpty() && submitted.remove(done.order) && idle
            if (close && !flight.whenOver(::finishIfIdle)) finish()
            close
        }, keep = { done, summary ->
            if (done.photos == photos) restore(summary.failed)
            done.photos == photos && chosen().containsAll(summary.failed)
        }) { showFoot() }
        build(page)
        showFoot()
        ProductInsets.apply(this, page)
        setContentView(page)
    }

    override fun onResume() {
        super.onResume()
        permissions.resume()
        V4PhotoBatches.watch(batch)
        results.resume()
        flight.ready()
        registerReceiver(newDay, IntentFilter(Intent.ACTION_DATE_CHANGED))
        load()
    }

    override fun onPause() {
        unregisterReceiver(newDay)
        handler.removeCallbacks(progress)
        V4PhotoBatches.unwatch(batch)
        results.pause()
        flight.stop()
        super.onPause()
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onRetainNonConfigurationInstance(): Any = submitted

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<out String>, answers: IntArray) {
        super.onRequestPermissionsResult(code, names, answers)
        permissions.onRequestPermissionsResult(code)
        load()
    }

    internal fun finishIfIdle() { if (idle) finish() }

    internal open fun back() = finish()

    internal fun settingsChoice() = UiText.text(if (photos) "사진 설정 열기" else "파일 설정 열기") to { ProductAccess.openFeatureSettings(this, feature) }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onBackPressed() = back()

    internal fun showFoot() {
        val count = chosenCount
        mac = requestedBy ?: RelayConfigurationStore.primaryPairingID(this)
        handler.removeCallbacks(progress)
        progress.run()
        choose.visibility = if (count > 0) View.VISIBLE else View.GONE
        foot.visibility = if (sending.visibility == View.VISIBLE || count > 0) View.VISIBLE else View.GONE
        if (count > 0) go.text = SendWords.choose(photos, count)
    }

    internal fun say(words: String, action: String? = null, run: (() -> Unit)? = null) = ui.toast(words, action, run = run)

    internal fun send(uris: List<Uri>) {
        if (uris.isEmpty()) return
        val asked = requestedBy
        val paired = { mac: String -> runCatching { RelayConfigurationStore.loadPairing(this, mac) != null }.getOrDefault(false) }
        if (!PhoneFilePickerPrompt.mayStage(asked, paired, settings.allows(SharingPreferences.FILES))) {
            say(UiText.text(PhoneFilePickerPrompt.CHANGED))
            return
        }
        if (!settings.enabled(feature)) {
            say(UiText.text(if (photos) "사진 공유가 꺼져 있어요" else "파일 공유가 꺼져 있어요"), UiText.text("설정 열기")) { ProductAccess.openFeatureSettings(this, feature) }
            return
        }
        if (!settings.connected) {
            SharePausedNotice.whenConnected(this, closed = {}) { send(uris) }
            return
        }
        submitted += V4PhotoBatches.send(applicationContext, uris, feature, asked) ?: return
        if (go.isShown) flight.fly(go, cards(uris.take(ProductSendScene.MOST)), uris.size, asked)
        keep(chosen() - uris.toSet())
        showFoot()
    }

    @Suppress("DEPRECATION")
    internal fun pickElsewhere() {
        runCatching {
            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(if (photos) "image/*" else "*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION), ELSEWHERE)
        }.onFailure { say(UiText.text("고르는 화면을 열지 못했어요")) }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(code: Int, result: Int, data: Intent?) {
        super.onActivityResult(code, result, data)
        if (code != ELSEWHERE || result != RESULT_OK || data == null) return
        val picked = data.clipData?.let { clip -> (0 until clip.itemCount).map { clip.getItemAt(it).uri } } ?: listOfNotNull(data.data)
        send(picked.distinct())
    }

    companion object {
        internal const val REQUESTED_BY = "local.androidrelay.extra.REQUESTED_BY"
        private const val ELSEWHERE = 921
        private const val TICK_MS = 150L
        private const val SLOW_TICK_MS = 1_000L
    }
}
