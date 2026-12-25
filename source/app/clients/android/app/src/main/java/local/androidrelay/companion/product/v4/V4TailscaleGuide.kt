package local.androidrelay.companion.product.v4

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import local.androidrelay.companion.LocalizedActivity
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductBasicParts
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductInsets
import local.androidrelay.companion.product.ProductName
import local.androidrelay.companion.product.ProductPage
import local.androidrelay.companion.product.ProductPip
import local.androidrelay.companion.product.ProductRow
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.product.ProductType

internal object V4TailscaleSteps {
    class Step(val title: String, val detail: String, val press: String, val hint: String = detail)

    const val TITLE = "Tailscale을 쓸 앱 고르기"
    const val OPEN = "Tailscale 열고 따라 하기"
    const val LAST = 5
    val ways = listOf("{0}만 쓰기", "일부 앱 빼기")

    private val only = listOf(
        Step("옵션 아이콘에서 ‘Switch to including’을 눌러 주세요", "확인 창이 뜨면 한 번 더 눌러 주세요. 이미 ‘Included apps’이면 넘어가 주세요", "‘Switch to including’",
            "옵션 아이콘 안에 있어요. 확인 창에서도 누르고, 없으면 넘겨 주세요"),
        Step("앱 목록에서 ‘{0}’을 체크해 주세요", "Tailscale을 쓰던 다른 앱도 함께 체크해 주세요", "‘{0}’ 체크"),
    )
    private val some = listOf(
        Step("‘Excluded apps’인지 확인해 주세요", "아니면 옵션 아이콘에서 ‘Switch to excluding’을 누르고, 확인 창에서 한 번 더 눌러 주세요", "‘Excluded apps’ 확인",
            "아니면 옵션 아이콘에서 ‘Switch to excluding’을 확인 창까지 눌러 주세요"),
        Step("Tailscale을 쓰지 않을 앱을 체크해 주세요", "‘{0}’은 체크하지 말아 주세요", "{0} 말고 체크", "뺄 앱만 체크하고 {0}은 체크하지 마세요"),
    )

    fun of(way: Int): List<Step> = listOf(
        Step("맨 위 프로필 사진을 눌러 주세요", "", "맨 위 프로필 사진", "눌러 주세요. 이 창을 누르면 다음으로 넘길 수 있어요"),
        Step("‘App split tunneling’을 눌러 주세요", "", "‘App split tunneling’", "목록에서 눌러 주세요"),
    ) + (if (way == 0) only else some) + Step("뒤로 나오면 저장돼요", "", "뒤로 나오면 저장돼요", "나온 뒤 이 창을 누르면 안내를 끝낼 수 있어요")

    fun result(inUse: Boolean) = if (inUse) "{0}이 Tailscale을 쓰고 있어요"
        else "{0}이 아직 Tailscale을 쓰지 않아요. 앱 목록과 Tailscale이 켜져 있는지 확인해 주세요"
}

internal data class V4TailscalePlace(val way: Int = 0, val step: Int = 0, val followed: Boolean = false) {
    fun choose(way: Int) = V4TailscalePlace(way)
    fun follow() = copy(step = step.coerceAtLeast(1), followed = true)
    fun to(step: Int) = copy(step = if (step > V4TailscaleSteps.LAST) 0 else step.coerceAtLeast(1))
    fun save() = intArrayOf(way, step, if (followed) 1 else 0)

    companion object {
        fun restore(saved: IntArray?) = saved?.let { V4TailscalePlace(it[0], it[1], it[2] == 1) } ?: V4TailscalePlace()
    }
}

class V4TailscaleGuideActivity : LocalizedActivity() {
    private val ui by lazy { ProductComponents(this) }
    private var place = V4TailscalePlace()
    private var rows = emptyList<ProductRow>()
    private lateinit var page: ProductPage
    private lateinit var list: LinearLayout
    private lateinit var result: TextView
    private lateinit var small: ProductPip.Column
    private lateinit var count: TextView
    private lateinit var press: TextView
    private lateinit var hint: TextView
    private val changed: () -> Unit = { runOnUiThread { if (!isFinishing) draw() } }
    private val orders = object : BroadcastReceiver() {
        override fun onReceive(context: Context, order: Intent) = move(order.getIntExtra(STEP, 1))
    }

    @SuppressLint("UnspecifiedRegisterReceiverFlag")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        place = V4TailscalePlace.restore(savedInstanceState?.getIntArray(PLACE))
        page = ui.page(UiText.text(V4TailscaleSteps.TITLE)) { finish() }
        list = ui.panel()
        page.body.addView(ui.segments(V4TailscaleSteps.ways.map(::say), place.way, UiText.text(V4TailscaleSteps.TITLE)) {
            place = place.choose(it)
            fill()
            draw()
        }, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = ui.theme.dp(16) })
        page.body.addView(list)
        result = ui.line("").apply {
            setPadding(0, 0, 0, ui.theme.dp(12))
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }
        page.foot(result, ui.mainButton(UiText.text(V4TailscaleSteps.OPEN), ::follow))
        ProductInsets.apply(this, page)
        count = ui.caption("")
        press = ui.text("", strong = true)
        hint = ui.caption("")
        small = ProductPip.Column(this, ui.theme).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(ui.theme.dp(16), 0, ui.theme.dp(16), 0)
            addView(count, LinearLayout.LayoutParams(-1, -2))
            addView(press, LinearLayout.LayoutParams(-1, -2))
            addView(hint, LinearLayout.LayoutParams(-1, -2))
            spares = listOf(count, hint)
        }
        setContentView(FrameLayout(this).apply {
            addView(page, FrameLayout.LayoutParams(-1, -1))
            addView(small, FrameLayout.LayoutParams(-1, -1))
        })
        val filter = IntentFilter(ORDER)
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(orders, filter, RECEIVER_NOT_EXPORTED) else registerReceiver(orders, filter)
        fill()
        draw()
    }

    override fun onStart() {
        super.onStart()
        ProductSignals.addListener(changed)
    }

    override fun onResume() {
        super.onResume()
        draw()
    }

    override fun onStop() {
        ProductSignals.removeListener(changed)
        if (ProductPip.closed(this)) finish()
        super.onStop()
    }

    override fun onDestroy() {
        unregisterReceiver(orders)
        super.onDestroy()
    }

    override fun onPictureInPictureModeChanged(inPip: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(inPip, newConfig)
        draw()
    }

    override fun onSaveInstanceState(out: Bundle) {
        out.putIntArray(PLACE, place.save())
        super.onSaveInstanceState(out)
    }

    private fun say(words: String) = UiText.format(words, ProductName.app)

    private fun follow() {
        val tailscale = packageManager.getLaunchIntentForPackage(TailscaleAddress.PACKAGE) ?: return
        place = place.follow()
        ProductPip.enter(this, ProductPip.params(actions()))
        startActivity(tailscale)
    }

    private fun move(step: Int) {
        place = place.to(step)
        draw()
        if (place.step == 0) startActivity(Intent(this, V4TailscaleGuideActivity::class.java))
        else if (isInPictureInPictureMode) setPictureInPictureParams(ProductPip.params(actions()))
    }

    private fun actions() = listOf(
        ProductPip.action(this, "back", UiText.text("이전"), place.step > 1, order(place.step - 1)),
        if (place.step < V4TailscaleSteps.LAST) ProductPip.action(this, "chev", UiText.text("다음"), true, order(place.step + 1))
        else ProductPip.action(this, "check", UiText.text("완료"), true, order(place.step + 1)),
    )

    private fun order(step: Int) = PendingIntent.getBroadcast(this, step,
        Intent(ORDER).setPackage(packageName).putExtra(STEP, step), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun fill() {
        list.removeAllViews()
        rows = V4TailscaleSteps.of(place.way).mapIndexed { index, step ->
            val number = ui.text("${index + 1}", ProductType.VALUE, ui.theme.secondary, strong = true).apply { fontFeatureSettings = ProductBasicParts.TABULAR }
            ui.row(say(step.title), say(step.detail), leading = number).also(list::addView)
        }
    }

    private fun draw() {
        val floating = isInPictureInPictureMode
        page.visibility = if (floating) View.GONE else View.VISIBLE
        small.visibility = if (floating) View.VISIBLE else View.GONE
        V4TailscaleSteps.of(place.way).getOrNull(place.step - 1)?.let {
            count.text = "${place.step}/${V4TailscaleSteps.LAST}"
            press.text = say(it.press)
            hint.text = say(it.hint)
        }
        rows.forEachIndexed { index, row -> row.showChosen(index + 1 == place.step) }
        result.visibility = if (place.followed) View.VISIBLE else View.GONE
        if (place.followed && !floating) {
            val inUse = TailscaleAddress.inUse(this)
            result.text = say(V4TailscaleSteps.result(inUse))
            result.setTextColor(if (inUse) ui.theme.secondary else ui.theme.warning)
        }
    }

    private companion object {
        const val PLACE = "place"
        const val STEP = "step"
        const val ORDER = "local.androidrelay.TAILSCALE_STEP"
    }
}
