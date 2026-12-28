package local.androidrelay.companion.product.v4

import android.annotation.SuppressLint
import android.graphics.PointF
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityNodeInfo
import local.androidrelay.companion.R
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.*
import local.androidrelay.companion.product.send.PhotoItem
import local.androidrelay.companion.product.send.PictureLoader
import local.androidrelay.companion.product.send.SendWords
import kotlin.math.abs

internal interface V4PhotoDesk {
    val chosen: MutableSet<Uri>
    val stage: ProductMacStage?
    val panel: V4PhotoPanel
    val pushable: Boolean
    fun showStage()
    fun blocked(): Boolean
    fun mayShare(): Boolean
    fun send(uris: List<Uri>): Boolean
    fun pushed()
    fun changed()
    fun hushed(on: Boolean)
    fun words(count: Int): ProductSendScene.Words
}

@SuppressLint("ViewConstructor")
internal class V4PhotoStrip(
    activity: android.app.Activity,
    ui: ProductComponents,
    private val desk: V4PhotoDesk,
    private val scene: ProductSendScene,
    private val pictures: PictureLoader<PhotoItem>,
    more: () -> Unit,
) : V4PhotoField(activity, ui, pictures, more) {
    private enum class Way { UNKNOWN, SCROLL, PANEL, HAND, NONE }

    private val theme = ui.theme
    private val main = Handler(android.os.Looper.getMainLooper())
    private val push = V4PhotoPush(desk.chosen, ViewConfiguration.getLongPressTimeout().toLong(), theme.px(1f))
    private val hold = Runnable { act(push.hold(SystemClock.uptimeMillis())) }
    private val trail = V4Trail()
    private val away = LinkedHashMap<ProductSendScene.Flight, List<Uri>>()
    private var flight: ProductSendScene.Flight? = null
    private var first = V4PhotoPush.Point(0f, 0f, 0)
    private var pointer = 0
    private var way = Way.UNKNOWN
    private var offX = 0f
    private var offY = 0f
    private var looked: Uri? = null
    var enlarge: (PhotoItem) -> Unit = {}
    val holds: Boolean get() = push.stage != V4PhotoPush.Stage.IDLE || way == Way.SCROLL || way == Way.PANEL

    override fun make() = super.make().apply {
        enlargeable()
        setOnClickListener { cell ->
            val photo = (cell.tag as? PhotoItem)?.uri ?: return@setOnClickListener
            if (!desk.chosen.add(photo)) desk.chosen.remove(photo)
            desk.changed()
        }
        accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                val photo = (host.tag as? PhotoItem)?.uri ?: return
                info.addAction(AccessibilityNodeInfo.AccessibilityAction(AccessibilityNodeInfo.ACTION_CLICK, UiText.text(if (photo in desk.chosen) "고르기 풀기" else "고르기")))
                info.addAction(AccessibilityNodeInfo.AccessibilityAction(R.id.product_send, SendWords.choose(true, V4PhotoPush.group(desk.chosen, photo).size)))
                info.addAction(AccessibilityNodeInfo.AccessibilityAction(R.id.product_photo_large, UiText.text("크게 보기")))
            }

            override fun performAccessibilityAction(host: View, action: Int, arguments: Bundle?): Boolean {
                val item = host.tag as? PhotoItem
                val photo = item?.uri
                if (item != null && action == R.id.product_photo_large) { enlarge(item); return true }
                if (action != R.id.product_send || photo == null) return super.performAccessibilityAction(host, action, arguments)
                return launch(V4PhotoPush.group(desk.chosen, photo))
            }
        }
    }

    fun mark() = mark(desk.chosen, away.values.flatten().toSet() + listOfNotNull(looked))

    fun look(uri: Uri?) {
        looked = uri
        mark()
    }

    private fun spot(uri: Uri): ProductSendSpot {
        val here = scene.where(this)
        val spot = placeOf(uri)?.let(::spot)
        val size = spot?.width() ?: places.strip
        val room = clipBounds?.height() ?: height
        return ProductSendSpot(
            here.x + (spot?.centerX() ?: (width / 2f)).coerceIn(-theme.px(NEAR), width + theme.px(NEAR)),
            here.y + (spot?.centerY() ?: (room / 2f)).coerceIn(-theme.px(NEAR), room + theme.px(NEAR)), size, size)
    }

    private fun picture(uri: Uri) = cell(uri)?.let { (it.image.drawable as? android.graphics.drawable.BitmapDrawable)?.bitmap }

    private fun cards(uris: List<Uri>) = uris.take(ProductSendScene.MOST).map { uri -> ProductSendCard(picture(uri), spot(uri).let { PointF(it.x, it.y) }) }

    private fun sharpen(uri: Uri, flight: ProductSendScene.Flight) {
        val photo = placeOf(uri)?.let(photos::getOrNull) ?: return
        pictures.large(photo, flight::sharpen)
    }

    private fun seen(uri: Uri): Boolean {
        val spot = placeOf(uri)?.takeIf { cell(uri) != null }?.let(::spot) ?: return false
        val edge = theme.px(NEAR)
        return spot.right > edge && spot.left < width - edge && spot.bottom > edge && spot.top < (clipBounds?.height() ?: height) - edge
    }

    fun launch(uris: List<Uri>): Boolean {
        val stage = desk.stage ?: return false
        val seen = shown.mapNotNull { (it.tag as? PhotoItem)?.uri }.filter { it in uris && seen(it) }.let { here -> uris.filter { it in here } }
        val lead = seen.getOrNull((seen.size - 1) / 2) ?: uris.firstOrNull() ?: return false
        val from = spot(lead)
        val shown = cards(listOf(lead) + uris.asSequence().filter { it != lead }.take(ProductSendScene.MOST - 1))
        if (!desk.send(uris)) return false
        desk.showStage()
        sharpen(lead, scene.launch(stage, shown, uris.size, from, held = if (grid) 1f else ProductSendScene.HELD))
        return true
    }

    override fun onInterceptTouchEvent(event: MotionEvent) = true

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            if (!desk.panel.still) return false
            pointer = event.getPointerId(0)
        }
        val at = point(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> down(event, at)
            MotionEvent.ACTION_MOVE -> move(at)
            MotionEvent.ACTION_UP -> up(event, at)
            MotionEvent.ACTION_POINTER_UP -> if (event.getPointerId(event.actionIndex) == pointer) up(event, at)
            MotionEvent.ACTION_CANCEL -> cut()
        }
        return true
    }

    override fun onWindowFocusChanged(focused: Boolean) {
        super.onWindowFocusChanged(focused)
        if (!focused) stop()
    }

    private fun point(event: MotionEvent): V4PhotoPush.Point {
        val index = event.findPointerIndex(pointer).coerceAtLeast(0)
        val at = scene.where(this)
        return V4PhotoPush.Point(at.x + event.getX(index), at.y + event.getY(index), event.eventTime)
    }

    private fun down(event: MotionEvent, at: V4PhotoPush.Point) {
        first = at
        trail.start(at)
        if (grid) parent.requestDisallowInterceptTouchEvent(true)
        if (halt()) {
            way = Way.SCROLL
            parent.requestDisallowInterceptTouchEvent(true)
            return
        }
        way = Way.UNKNOWN
        val photo = under(event.x, event.y)?.tag as? PhotoItem ?: return push.leave()
        way = Way.HAND
        if (grid) push.down(photo.uri, at, scene.floor(desk.stage), mayHurry = false, rise = LIFTED)
        else push.down(photo.uri, at, line(), desk.pushable)
        again()
    }

    private fun line(): Float {
        val box = scene.where(desk.panel).y + desk.panel.top
        val stage = desk.stage ?: return box
        return maxOf(box, scene.where(stage).y + stage.height)
    }

    private fun move(at: V4PhotoPush.Point) {
        val last = trail.last ?: at
        trail.add(at)
        if (way == Way.HAND) {
            act(push.move(at))
            if (push.stage != V4PhotoPush.Stage.IDLE) return
            way = Way.UNKNOWN
        }
        if (way == Way.UNKNOWN) decide(at)
        when (way) {
            Way.SCROLL -> drag(if (grid) at.y - last.y else at.x - last.x)
            Way.PANEL -> desk.panel.pull(at.y)
            else -> Unit
        }
    }

    private fun decide(at: V4PhotoPush.Point) {
        val x = at.x - first.x
        val y = at.y - first.y
        if (maxOf(abs(x), abs(y)) < theme.px(V4PhotoPush.START.toFloat())) return
        val upright = abs(y) > abs(x)
        way = when {
            !grid && upright && y > 0 && desk.pushable && desk.panel.usable -> Way.PANEL
            upright != grid -> Way.NONE
            grid && y > 0 && atTop -> Way.PANEL
            else -> Way.SCROLL
        }
        if (way != Way.NONE) parent.requestDisallowInterceptTouchEvent(true)
        if (way == Way.PANEL) desk.panel.grab(at.y)
    }

    private fun up(event: MotionEvent, at: V4PhotoPush.Point) {
        trail.add(at)
        when (way) {
            Way.HAND -> end(event, at)
            Way.SCROLL -> fling(if (grid) trail.speedY else trail.speedX)
            Way.PANEL -> desk.panel.let(trail.speedY)
            else -> Unit
        }
        way = Way.UNKNOWN
    }

    private fun again() {
        main.removeCallbacks(hold)
        push.wait(SystemClock.uptimeMillis())?.let { main.postDelayed(hold, it) }
    }

    private fun act(act: V4PhotoPush.Act) {
        when (act) {
            V4PhotoPush.Act.PICK -> {
                parent.requestDisallowInterceptTouchEvent(true)
                performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK)
                desk.changed()
                again()
            }
            V4PhotoPush.Act.LIFT -> lift()
            V4PhotoPush.Act.LEAVE -> main.removeCallbacks(hold)
            else -> follow()
        }
    }

    private fun lift() {
        main.removeCallbacks(hold)
        parent.requestDisallowInterceptTouchEvent(true)
        val stage = desk.stage
        val held = push.photo
        val at = push.last
        if (stage == null || held == null || at == null || desk.blocked()) {
            push.settle(false)
            desk.changed()
            return
        }
        performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        val from = spot(held)
        offX = from.x - at.x
        offY = from.y - at.y
        val title = PointF(scene.where(this).x + theme.dp(12), push.line + theme.dp(12)).takeUnless { grid }
        val lifted = scene.lift(stage, cards(listOf(held) + push.items.asSequence().filter { it != held }.take(ProductSendScene.MOST - 1)),
            push.items.size, from, desk.words(push.items.size), title, push.line, push.hurried)
        desk.showStage()
        flight = lifted
        away[lifted] = push.items
        desk.hushed(true)
        desk.changed()
        sharpen(held, lifted)
        follow()
    }

    private fun follow() {
        val now = flight ?: return
        val at = push.last ?: return
        now.move(at.x + offX, at.y + offY)
        now.toward(push.over, push.filled)
    }

    private fun end(event: MotionEvent, at: V4PhotoPush.Point) {
        main.removeCallbacks(hold)
        when (push.up(at)) {
            V4PhotoPush.End.TAP -> under(event.x, event.y)?.let { cell ->
                val corner = theme.dp(CORNER)
                val photo = cell.tag as? PhotoItem
                if (photo != null && event.x > cell.right - corner && event.y > cell.bottom - corner) enlarge(photo) else cell.performClick()
            }
            V4PhotoPush.End.SEND -> {
                val sent = desk.send(push.items)
                push.settle(sent)
                if (sent) {
                    desk.pushed()
                    val now = flight
                    letGo()
                    away.remove(now)
                    now?.fly(push.speedX, push.speedY)
                } else back()
            }
            V4PhotoPush.End.RETURN -> back()
            else -> Unit
        }
        desk.changed()
    }

    private fun letGo() {
        flight = null
        desk.hushed(false)
    }

    private fun back() {
        val now = flight ?: return
        letGo()
        val home = push.photo?.let(::spot) ?: return stop()
        now.fall(home.x, home.y) { away.remove(now); mark() }
    }

    private fun cut() {
        main.removeCallbacks(hold)
        if (way == Way.PANEL) desk.panel.let(0f)
        way = Way.UNKNOWN
        val lifted = push.stage == V4PhotoPush.Stage.UP
        push.settle(false)
        if (!lifted) return
        back()
        desk.changed()
    }

    fun stop() {
        main.removeCallbacks(hold)
        halt()
        if (way == Way.PANEL) desk.panel.let(0f)
        way = Way.UNKNOWN
        val held = push.stage != V4PhotoPush.Stage.IDLE
        push.settle(false)
        letGo()
        away.clear()
        scene.stop()
        if (held) desk.changed() else mark()
    }

    private companion object {
        const val NEAR = 10f
        const val LIFTED = 56
        const val CORNER = 36
    }
}
