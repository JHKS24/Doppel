package local.androidrelay.companion.product.send

import android.annotation.SuppressLint
import android.content.Context
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.ListView
import android.widget.TextView
import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductPhotoCell

@SuppressLint("ViewConstructor")
internal class PhotoLineView(context: Context, val cells: List<ProductPhotoCell>, private val gap: Int) : ViewGroup(context) {
    init { cells.forEach(::addView) }

    private fun size(width: Int) = (width - gap * (cells.size - 1)) / cells.size

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val side = size(width)
        val exact = MeasureSpec.makeMeasureSpec(side, MeasureSpec.EXACTLY)
        cells.forEach { it.measure(exact, exact) }
        setMeasuredDimension(width, side + paddingBottom)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val side = size(right - left)
        cells.forEachIndexed { index, cell ->
            val at = index * (side + gap)
            val from = if (layoutDirection == LAYOUT_DIRECTION_RTL) right - left - at - side else at
            cell.layout(from, 0, from + side, side)
        }
    }
}

internal class PhotoList(context: Context) : ListView(context) {
    var ranging = false
        private set
    var reached: (PhotoItem) -> Unit = {}
    private var touched = false
    private var x = 0f
    private var y = 0f
    private val scroll = object : Runnable {
        override fun run() {
            val edge = height / EDGE
            val step = when {
                y < edge -> -((edge - y) / edge * STEP * resources.displayMetrics.density).toInt()
                y > height - edge -> ((y - height + edge) / edge * STEP * resources.displayMetrics.density).toInt()
                else -> 0
            }
            if (!ranging) return
            if (step != 0 && canScrollList(step)) {
                scrollListBy(step)
                reach()
            }
            postOnAnimation(this)
        }
    }

    init {
        divider = null
        selector = context.getDrawable(android.R.color.transparent)
        isVerticalScrollBarEnabled = true
        isFastScrollEnabled = false
        cacheColorHint = android.graphics.Color.TRANSPARENT
    }

    fun beginRange() {
        if (!touched) return
        ranging = true
        postOnAnimation(scroll)
    }

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean = ranging || super.onInterceptTouchEvent(event)

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        x = event.x
        y = event.y
        touched = event.actionMasked != MotionEvent.ACTION_UP && event.actionMasked != MotionEvent.ACTION_CANCEL
        val done = super.dispatchTouchEvent(event)
        if (!touched) ranging = false
        return done
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!ranging) return super.onTouchEvent(event)
        if (event.actionMasked == MotionEvent.ACTION_MOVE) reach()
        return true
    }

    private fun reach() {
        val line = pointToPosition(x.toInt(), y.toInt()).takeIf { it >= 0 }?.let { getChildAt(it - firstVisiblePosition) } as? PhotoLineView ?: return
        val inside = x - line.left
        val cell = line.cells.firstOrNull { it.visibility == View.VISIBLE && inside >= it.left && inside < it.right } ?: return
        (cell.tag as? PhotoItem)?.let(reached)
    }

    private companion object {
        const val EDGE = 6f
        const val STEP = 18f
    }
}

internal data class PhotoPosition(val id: Long, val top: Int) {
    fun save(out: Bundle) {
        out.putLong("firstPhoto", id)
        out.putInt("photoTop", top)
    }

    fun row(photos: List<PhotoItem>, lines: List<PhotoLine>): Int {
        val at = photos.indexOfFirst { it.id == id }
        return lines.indexOfFirst { it is PhotoLine.Row && at in it.start until it.start + it.count }
    }

    companion object {
        fun read(saved: Bundle?) = saved?.takeIf { it.containsKey("firstPhoto") }
            ?.let { PhotoPosition(it.getLong("firstPhoto"), it.getInt("photoTop")) }
    }
}

internal class PhotoLineAdapter(
    private val ui: ProductComponents,
    private val pictures: PictureLoader<PhotoItem>,
    private val order: PickOrder<PhotoItem>,
    private val day: (PhotoLine.Day) -> String,
    private val tap: (PhotoItem) -> Unit,
    private val press: (PhotoItem) -> Unit,
) : BaseAdapter() {
    private var photos: List<PhotoItem> = emptyList()
    private var lines: List<PhotoLine> = emptyList()
    private var columns = 3

    fun position(list: ListView): PhotoPosition? {
        val first = list.firstVisiblePosition - list.headerViewsCount
        val child = if (lines.getOrNull(first) is PhotoLine.Day) 1 else 0
        val row = lines.getOrNull(first + child) as? PhotoLine.Row ?: return null
        val top = list.getChildAt(child)?.top ?: return null
        return PhotoPosition(photos[row.start].id, top - list.paddingTop)
    }

    fun show(list: ListView, photos: List<PhotoItem>, lines: List<PhotoLine>, columns: Int, saved: PhotoPosition?) {
        val anchor = saved ?: if (this.columns == columns) null else position(list)
        this.photos = photos
        this.lines = lines
        this.columns = columns
        notifyDataSetChanged()
        if (anchor != null) {
            val row = anchor.row(photos, lines)
            if (row >= 0) list.setSelectionFromTop(row + list.headerViewsCount, anchor.top)
        }
    }

    fun mark(list: ListView) {
        for (at in 0 until list.childCount) {
            val row = list.getChildAt(at) as? PhotoLineView ?: continue
            row.cells.forEach { cell -> (cell.tag as? PhotoItem)?.let { cell.choose(order.place(it)); cell.sent(SentPhotos.now.state(it)) } }
        }
    }

    override fun getCount() = lines.size
    override fun getItem(position: Int) = lines[position]
    override fun getItemId(position: Int) = position.toLong()
    override fun getViewTypeCount() = 2
    override fun getItemViewType(position: Int) = if (lines[position] is PhotoLine.Day) 0 else 1
    override fun areAllItemsEnabled() = false
    override fun isEnabled(position: Int) = false

    override fun getView(position: Int, reused: View?, parent: ViewGroup): View = when (val line = lines[position]) {
        is PhotoLine.Day -> (reused as? TextView ?: ui.caption("").apply {
            isAccessibilityHeading = true
            setPadding(ui.theme.dp(24), 0, ui.theme.dp(24), ui.theme.dp(6))
        }).apply { text = day(line) }
        is PhotoLine.Row -> ((reused as? PhotoLineView)?.takeIf { it.cells.size == columns } ?: row(parent.context)).apply { fill(this, line) }
    }

    private fun row(context: Context) = PhotoLineView(context, List(columns) {
        ui.photo().apply {
            setOnClickListener { (tag as? PhotoItem)?.let(tap) }
            setOnLongClickListener { (tag as? PhotoItem)?.let(press) != null }
        }
    }, ui.theme.dp(2))

    private fun fill(row: PhotoLineView, line: PhotoLine.Row) {
        row.setPadding(0, 0, 0, ui.theme.dp(if (line.last) 22 else 2))
        row.cells.forEachIndexed { index, cell ->
            val photo = if (index < line.count) photos[line.start + index] else null
            cell.tag = photo
            cell.visibility = if (photo == null) View.INVISIBLE else View.VISIBLE
            if (photo == null) {
                pictures.stop(cell.image)
                cell.image.setImageDrawable(null)
                return@forEachIndexed
            }
            val name = UiText.format("{0}, 사진 {1}", day(PhotoLine.Day(PhotoLine.dayOf(photo.at, java.time.ZoneId.systemDefault()))), line.start + index + 1)
            cell.contentDescription = if (SentPhotos.now.state(photo) == SentPhotos.State.SENT) UiText.format("{0}, Mac으로 보낸 사진", name) else name
            cell.choose(order.place(photo))
            cell.sent(SentPhotos.now.state(photo))
            pictures.show(cell.image, photo)
        }
    }
}
