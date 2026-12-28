package local.androidrelay.companion.product

import android.app.Activity
import android.content.Context
import android.graphics.Rect
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.AbsListView
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import local.androidrelay.companion.UiText

internal class ProductPageScroll(context: Context) : ScrollView(context) {
    var moved: (Int) -> Unit = {}

    init {
        isFillViewport = true
        isVerticalScrollBarEnabled = false
        clipToPadding = false
    }

    override fun onScrollChanged(left: Int, top: Int, oldLeft: Int, oldTop: Int) {
        super.onScrollChanged(left, top, oldLeft, oldTop)
        moved(top)
    }
}

internal class ProductPageBody(context: Context, private val limit: Int) : LinearLayout(context) {
    init {
        orientation = VERTICAL
        clipToPadding = false
        clipChildren = false
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = minOf(MeasureSpec.getSize(widthMeasureSpec), limit)
        super.onMeasure(MeasureSpec.makeMeasureSpec(width, MeasureSpec.EXACTLY), heightMeasureSpec)
    }
}

internal class ProductPage(
    activity: Activity,
    private val ui: ProductBasicParts,
    title: String,
    end: List<View>,
    field: View? = null,
    headed: Boolean = true,
    back: () -> Unit,
) : LinearLayout(activity) {
    private val theme = ui.theme
    val barHeight = theme.dp(BAR)
    private val bar = LinearLayout(activity)
    private var compactSearch: EditText? = null
    private val big = ui.text(title, ProductType.PAGE, strong = true).apply {
        isAccessibilityHeading = true
        setPadding(theme.dp(TITLE_SIDE), theme.dp(6), theme.dp(TITLE_SIDE), theme.dp(18))
    }
    private val small = ui.text(title, strong = true).apply {
        maxLines = 1
        ellipsize = android.text.TextUtils.TruncateAt.END
        if (headed) {
            alpha = 0f
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        } else isAccessibilityHeading = true
    }
    private val head = FrameLayout(activity)
    val body = ProductPageBody(activity, theme.dp(ProductTheme.PAGE_WIDTH)).apply {
        setPadding(theme.dp(ProductTheme.GUTTER), 0, theme.dp(ProductTheme.GUTTER), theme.dp(BOTTOM))
    }
    val scroll = ProductPageScroll(activity)

    init {
        orientation = VERTICAL
        background = theme.screen()
        accessibilityPaneTitle = title
        addView(bar.apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = barHeight
            setPadding(theme.dp(12), 0, theme.dp(12), 0)
            addView(ui.iconButton("back", UiText.text("뒤로"), action = back))
            addView(field ?: small, LayoutParams(0, -2, 1f).apply { marginStart = theme.dp(4); marginEnd = theme.dp(8) })
            end.forEach { addView(it) }
        }, LayoutParams(-1, -2))
        if (field == null && headed) {
            head.addView(big, FrameLayout.LayoutParams(-1, -2))
            body.addView(head, LayoutParams(-1, -2))
        } else if (field != null) {
            addView(View(activity).apply { setBackgroundColor(theme.border) }, LayoutParams(-1, theme.dp(1).coerceAtLeast(1)))
            body.setPadding(body.paddingLeft, theme.dp(if (resources.configuration.screenHeightDp < SHORT_DP) 4 else 16), body.paddingRight, body.paddingBottom)
        }
        scroll.addView(body, FrameLayout.LayoutParams(-1, -2, Gravity.CENTER_HORIZONTAL))
        scroll.moved = ::showTitle
        addView(scroll, LayoutParams(-1, 0, 1f))
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val input = (findFocus() as? EditText)?.takeIf { it.imeOptions and EditorInfo.IME_MASK_ACTION == EditorInfo.IME_ACTION_SEARCH }
        if (input != null || compactSearch != null) {
            val height = MeasureSpec.getSize(heightMeasureSpec) - paddingTop - paddingBottom
            val row = theme.dp(ProductTheme.MIN_TARGET_DP)
            val inset = theme.dp(ProductDraftLayout.FIELD_INSET)
            val compact = input?.takeIf {
                MeasureSpec.getMode(heightMeasureSpec) != MeasureSpec.UNSPECIFIED &&
                    ProductDraftLayout.compactSearch(height, barHeight, ProductDraftLayout.lineHeight(it), inset, row)
            }
            if (compact !== compactSearch) {
                compactSearch?.setPadding(0, inset, 0, inset)
                compactSearch = compact
                compact?.setPadding(0, 0, 0, 0)
                bar.minimumHeight = if (compact == null) barHeight else row
            }
        }
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val oldHeight = scroll.height
        val oldBody = body.height
        super.onLayout(changed, left, top, right, bottom)
        if (scroll.height == oldHeight && body.height == oldBody) return
        val input = scroll.findFocus() as? EditText ?: return
        if (input.imeOptions and EditorInfo.IME_MASK_ACTION == EditorInfo.IME_ACTION_SEARCH) {
            input.requestRectangleOnScreen(Rect(0, 0, input.width, input.height), true)
        }
    }

    var title: String = title
        set(value) {
            if (field == value) return
            field = value
            big.text = value
            small.text = value
            accessibilityPaneTitle = value
        }

    fun beside(words: CharSequence) {
        if (head.childCount > 0) big.text = ui.noted(title, words, ProductType.PAGE, ProductType.VALUE)
        else small.text = if (words.isEmpty()) title else ui.noted(title, words)
    }

    fun subtitle(words: CharSequence) {
        big.setPadding(theme.dp(TITLE_SIDE), theme.dp(6), theme.dp(TITLE_SIDE), theme.dp(14))
        body.addView(ui.line(words).apply { setPadding(theme.dp(TITLE_SIDE), 0, theme.dp(TITLE_SIDE), theme.dp(16)) }, 1, LayoutParams(-1, -2))
    }

    fun bleed(view: View, height: Int = -2) {
        val side = -theme.dp(ProductTheme.GUTTER)
        body.addView(view, LayoutParams(-1, height).apply { marginStart = side; marginEnd = side })
    }

    fun foot(vararg views: View): View {
        val bar = ui.column().apply {
            addView(View(context).apply { setBackgroundColor(theme.border) }, LayoutParams(-1, theme.dp(1).coerceAtLeast(1)))
            addView(ProductPageBody(context, theme.dp(ProductTheme.PAGE_WIDTH)).apply {
                setPadding(theme.dp(24), theme.dp(12), theme.dp(24), theme.dp(16))
                views.forEach { addView(it, it.layoutParams as? LayoutParams ?: LayoutParams(-1, -2)) }
            }, LayoutParams(-1, -2).apply { gravity = Gravity.CENTER_HORIZONTAL })
        }
        addView(bar, LayoutParams(-1, -2))
        return bar
    }

    fun list(view: AbsListView, limited: Boolean = false) {
        body.removeView(head)
        removeView(scroll)
        val frame = object : FrameLayout(context) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val side = if (limited) ((MeasureSpec.getSize(widthMeasureSpec) - theme.dp(ProductTheme.PAGE_WIDTH)) / 2).coerceAtLeast(0) else 0
                if (paddingLeft != side) setPadding(side, 0, side, 0)
                measureChild(head, widthMeasureSpec, MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED))
                room(view, head.measuredHeight)
                super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            }
        }
        head.setPadding(theme.dp(ProductTheme.GUTTER), 0, theme.dp(ProductTheme.GUTTER), 0)
        frame.addView(view, FrameLayout.LayoutParams(-1, -1))
        frame.addView(head, FrameLayout.LayoutParams(-1, -2))
        addView(frame, 1, LayoutParams(-1, 0, 1f))
        view.clipToPadding = false
        view.setOnScrollListener(object : AbsListView.OnScrollListener {
            override fun onScrollStateChanged(list: AbsListView, state: Int) {}
            override fun onScroll(list: AbsListView, first: Int, count: Int, total: Int) {
                val top = list.getChildAt(0)
                val moved = when {
                    top == null -> 0
                    first == 0 -> list.paddingTop - top.top
                    else -> head.height
                }.coerceIn(0, maxOf(head.height, 0))
                head.translationY = -moved.toFloat()
                showTitle(moved)
            }
        })
    }

    private fun room(view: AbsListView, height: Int) {
        val before = view.paddingTop
        if (before == height) return
        val first = view.getChildAt(0)
        val atTop = first != null && view.firstVisiblePosition == 0 && first.top >= view.listPaddingTop
        view.setPadding(view.paddingLeft, height, view.paddingRight, view.paddingBottom)
        if (atTop) view.post { view.scrollListBy(before - height) }
    }

    private fun showTitle(moved: Int) {
        val gone = big.height - big.paddingBottom
        if (gone <= 0) return
        small.alpha = ((moved - gone * .5f) / (gone * .5f)).coerceIn(0f, 1f)
    }

    private companion object {
        const val BAR = 56
        const val SHORT_DP = 480
        const val TITLE_SIDE = 8
        const val BOTTOM = 32
    }
}
