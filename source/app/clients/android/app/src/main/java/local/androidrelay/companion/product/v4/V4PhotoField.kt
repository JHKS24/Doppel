package local.androidrelay.companion.product.v4

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.RectF
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
import android.widget.OverScroller
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductPhotoCell
import local.androidrelay.companion.product.send.PhotoItem
import local.androidrelay.companion.product.send.PictureLoader
import local.androidrelay.companion.product.send.SentPhotos
import kotlin.math.roundToInt

@SuppressLint("ViewConstructor")
internal open class V4PhotoField(
    context: Context,
    private val ui: ProductComponents,
    private val pictures: PictureLoader<PhotoItem>,
    private val more: () -> Unit,
    val places: V4PhotoPlaces = V4PhotoPlaces(ui.theme.px(ProductPhotoCell.STRIP_DP.toFloat()), ui.theme.px(GAP), ui.theme.px(SIDE), ui.theme.px(WISH)),
    private val look: ProductPhotoCell.Look = ProductPhotoCell.Look.STRIP,
    private val tall: Int? = null,
) : ViewGroup(context) {
    private val theme = ui.theme
    var photos: List<PhotoItem> = emptyList()
        private set
    var open = 0f
        private set
    val grid get() = open > 0f
    private var along = 0f
    private var down = 0f
    private var openedAt = 0f
    private var picked: Map<Uri, Int> = emptyMap()
    private var gone: Set<Uri> = emptySet()
    private val at = HashMap<Long, Int>()
    private val cells = HashMap<Int, ProductPhotoCell>()
    private val spare = ArrayList<ProductPhotoCell>()
    private var drawing = IntArray(0)
    private val scroller = OverScroller(context)
    private val glide = object : Runnable {
        override fun run() {
            if (!scroller.computeScrollOffset()) return
            if (grid) down = scroller.currY.toFloat() else along = scroller.currX.toFloat()
            place()
            postOnAnimation(this)
        }
    }
    val atTop get() = down <= 0f
    val shown: Collection<ProductPhotoCell> get() = cells.values

    init {
        isChildrenDrawingOrderEnabled = true
        clipToPadding = false
    }

    fun show(next: List<PhotoItem>, hold: Boolean) {
        val first = if (grid) places.firstInGrid(down) else places.firstInStrip(along)
        val anchor = photos.getOrNull(first)?.takeIf { hold || (if (grid) down else along) > 0f }
        photos = next
        places.count = next.size
        at.clear()
        next.forEachIndexed { place, photo -> at[photo.id] = place }
        val now = anchor?.let { at[it.id] }
        if (now != null) {
            if (grid) down += places.gridTop(now) - places.gridTop(first) else along += places.stripLeft(now) - places.stripLeft(first)
        }
        cells.keys.filter { it >= next.size }.forEach(::release)
        place()
    }

    fun mark(chosen: Collection<Uri>, away: Set<Uri> = gone) {
        picked = chosen.withIndex().associate { it.value to it.index + 1 }
        gone = away
        cells.values.forEach(::dress)
    }

    fun placeOf(uri: Uri): Int? = uri.lastPathSegment?.toLongOrNull()?.let(at::get)

    fun cell(uri: Uri): ProductPhotoCell? = placeOf(uri)?.let(cells::get)

    fun under(x: Float, y: Float): ProductPhotoCell? = cells.values.firstOrNull { x >= it.left && x < it.right && y >= it.top && y < it.bottom }

    fun spot(place: Int): RectF {
        val size = if (grid) places.cell else places.strip
        val left = if (grid) places.gridLeft(place) else places.stripLeft(place) - along
        val top = if (grid) places.gridTop(place) - down else 0f
        return RectF(left, top, left + size, top + size)
    }

    fun near() = more()

    fun seat(): Pair<Int, Float>? {
        val place = if (grid) places.firstInGrid(down) else places.firstInStrip(along)
        return if (place in photos.indices) place to (if (grid) 0f else along - places.stripLeft(place)) else null
    }

    fun sit(photo: Long, off: Float) {
        along = places.stripLeft(at[photo] ?: return) + off
        place()
    }

    fun center(place: Int, smooth: Boolean) {
        halt()
        val goal = (places.stripLeft(place) + places.strip / 2f - width / 2f).coerceIn(0f, places.stripEnd)
        if (smooth) {
            scroller.startScroll(along.roundToInt(), 0, (goal - along).roundToInt(), 0)
            postOnAnimation(glide)
        } else {
            along = goal
            place()
        }
    }

    fun reveal(place: Int) {
        halt()
        val spot = spot(place)
        if (grid) down += outside(spot.top, spot.bottom, height.toFloat()) else along += outside(spot.left, spot.right, width.toFloat())
        place()
    }

    private fun outside(from: Float, to: Float, room: Float) = when {
        from < 0f -> from - theme.px(SIDE)
        to > room -> to - room + theme.px(SIDE)
        else -> 0f
    }

    fun prepare() {
        halt()
        if (open == 0f) {
            down = places.opened(along, height.toFloat())
            openedAt = down
        } else if (open == 1f && kotlin.math.abs(down - openedAt) > theme.px(MOVED)) along = places.folded(down)
    }

    fun unfold(next: Float) {
        val was = grid
        open = next
        if (!grid) down = 0f
        if (was != grid) cells.values.forEach(::size)
        place()
    }

    fun drag(by: Float) {
        if (grid) down -= by else along -= by
        place()
    }

    fun fling(speed: Float) {
        val limit = if (grid) places.gridEnd(height.toFloat()) else places.stripEnd
        if (grid) scroller.fling(0, down.roundToInt(), 0, -speed.roundToInt(), 0, 0, 0, limit.roundToInt())
        else scroller.fling(along.roundToInt(), 0, -speed.roundToInt(), 0, 0, limit.roundToInt(), 0, 0)
        postOnAnimation(glide)
    }

    fun halt(): Boolean {
        val moving = !scroller.isFinished
        scroller.forceFinished(true)
        removeCallbacks(glide)
        return moving
    }

    private fun side() = (if (grid) places.cell else places.strip).roundToInt()

    private fun measure(cell: View) = cell.measure(MeasureSpec.makeMeasureSpec(side(), MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(tall ?: side(), MeasureSpec.EXACTLY))

    private fun size(cell: ProductPhotoCell) {
        measure(cell)
        cell.layout(cell.left, cell.top, cell.left + cell.measuredWidth, cell.top + cell.measuredHeight)
    }

    private fun place() {
        if (width == 0 || height == 0) return
        along = along.coerceIn(0f, places.stripEnd)
        if (grid) down = down.coerceIn(0f, places.gridEnd(height.toFloat()))
        val strip = if (open < 1f) places.stripSpan(along) else IntRange.EMPTY
        val sheet = if (grid) places.gridSpan(down, height.toFloat()) else IntRange.EMPTY
        cells.keys.filter { it !in strip && it !in sheet }.forEach(::release)
        val lead = places.leadRow(down)
        for (place in strip) put(place, V4PhotoPlaces.way(true, place / places.columns == lead, place in sheet, open))
        for (place in sheet) if (place !in strip) put(place, V4PhotoPlaces.way(false, false, true, open))
        drawing = if (open > 0f && open < 1f) {
            val over = strip.mapNotNullTo(HashSet<View>()) { cells[it] }
            (0 until childCount).sortedBy { getChildAt(it) in over }.toIntArray()
        } else IntArray(0)
        val end = if (grid) sheet.last else strip.last
        val screen = if (grid) (height / places.step).toInt() * places.columns else (width / places.strip).toInt()
        if (end >= photos.size - SCREENS * screen) more()
    }

    private fun put(place: Int, way: V4PhotoPlaces.Way) {
        val cell = cells[place] ?: take(place)
        fill(cell, photos[place])
        val left = places.stripLeft(place) - along
        val top = places.gridTop(place) - down
        val x = when (way.at) {
            V4PhotoPlaces.At.STRIP -> left + theme.px(SLIPS) * open
            V4PhotoPlaces.At.BETWEEN -> left + (places.gridLeft(place) - left) * open
            V4PhotoPlaces.At.GRID -> places.gridLeft(place)
        }
        val y = when (way.at) {
            V4PhotoPlaces.At.STRIP -> tall?.let { (height - it) / 2f } ?: 0f
            V4PhotoPlaces.At.BETWEEN -> top * open
            V4PhotoPlaces.At.GRID -> top
        }
        cell.offsetLeftAndRight(x.roundToInt() - cell.left)
        cell.offsetTopAndBottom(y.roundToInt() - cell.top)
        val small = if (grid) places.strip / places.cell else 1f
        val scale = when (way.at) {
            V4PhotoPlaces.At.STRIP -> small
            V4PhotoPlaces.At.BETWEEN -> small + (1f - small) * open
            V4PhotoPlaces.At.GRID -> 1f
        }
        cell.scaleX = scale
        cell.scaleY = scale
        cell.alpha = way.alpha
    }

    private fun take(place: Int): ProductPhotoCell {
        val cell = spare.removeLastOrNull() ?: make().also { addViewInLayout(it, -1, LayoutParams(-2, -2), true) }
        cell.visibility = VISIBLE
        cells[place] = cell
        if (cell.width != side()) size(cell)
        return cell
    }

    protected open fun make() = ui.photo().apply {
        show(look)
        pivotX = 0f
        pivotY = 0f
    }

    private fun release(place: Int) {
        val cell = cells.remove(place) ?: return
        if (cell.isFocused) cell.clearFocus()
        pictures.stop(cell.image)
        cell.tag = null
        cell.visibility = INVISIBLE
        spare += cell
    }

    private fun fill(cell: ProductPhotoCell, photo: PhotoItem) {
        if (cell.tag == photo) return
        cell.tag = photo
        pictures.show(cell.image, photo)
        dress(cell)
    }

    open fun dress(cell: ProductPhotoCell) {
        val photo = cell.tag as? PhotoItem ?: return
        val place = at[photo.id] ?: return
        val state = SentPhotos.now.state(photo)
        cell.choose(picked[photo.uri] ?: 0)
        cell.sent(state)
        cell.blank(photo.uri in gone)
        val words = UiText.format("최근 사진 {0}", place + 1).let { if (state == SentPhotos.State.SENT) UiText.format("{0}, Mac으로 보낸 사진", it) else it }
        if (cell.contentDescription != words) cell.contentDescription = words
    }

    override fun getChildDrawingOrder(count: Int, position: Int) = if (drawing.size == count) drawing[position] else position

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.EXACTLY) MeasureSpec.getSize(heightMeasureSpec) else suggestedMinimumHeight)
        places.wide = measuredWidth.toFloat()
        for (place in 0 until childCount) measure(getChildAt(place))
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        for (place in 0 until childCount) getChildAt(place).let { it.layout(it.left, it.top, it.left + it.measuredWidth, it.top + it.measuredHeight) }
        place()
    }

    override fun requestChildFocus(child: View, focused: View?) {
        super.requestChildFocus(child, focused)
        if (!isInTouchMode) cells.entries.firstOrNull { it.value === child }?.let { reveal(it.key) }
    }

    override fun canScrollHorizontally(direction: Int) = !grid && (if (direction < 0) along > 0f else along < places.stripEnd)

    override fun canScrollVertically(direction: Int) = grid && (if (direction < 0) down > 0f else down < places.gridEnd(height.toFloat()))

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        val back = canScrollHorizontally(-1) || canScrollVertically(-1)
        val on = canScrollHorizontally(1) || canScrollVertically(1)
        info.className = "android.widget.GridView"
        info.isScrollable = back || on
        if (back) info.addAction(AccessibilityAction.ACTION_SCROLL_BACKWARD)
        if (on) info.addAction(AccessibilityAction.ACTION_SCROLL_FORWARD)
    }

    override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
        val way = when (action) {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> -1
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> 1
            else -> return super.performAccessibilityAction(action, arguments)
        }
        halt()
        drag(way * if (grid) (height / places.step).toInt().coerceAtLeast(1) * places.step else width * PAGE)
        return true
    }

    protected companion object {
        const val GAP = 4f
        const val SIDE = 12f
        const val WISH = 84f
        const val SLIPS = 40f
        const val MOVED = 8f
        const val PAGE = .8f
        const val SCREENS = 2
    }
}
