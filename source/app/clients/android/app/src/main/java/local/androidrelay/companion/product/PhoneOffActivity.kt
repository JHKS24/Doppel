package local.androidrelay.companion.product

import android.os.Bundle
import android.widget.Toast

class PhoneOffActivity : local.androidrelay.companion.LocalizedActivity() {
    private var sheet: ProductOffSheet? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val settings = ProductSettings(this)
        if (settings.off) {
            Toast.makeText(this, PhoneOff.noticeText(this, settings.offUntil, System.currentTimeMillis()), Toast.LENGTH_LONG).show()
            finish()
            return
        }
        sheet = ProductOffSheet(this, ProductComponents(this), ::finish) { until ->
            PhoneOff.request(this, until)
            finish()
        }.also { it.show(savedInstanceState?.getInt(PLACE, ProductOffSheet.HOURS) ?: ProductOffSheet.HOURS) }
    }

    override fun onSaveInstanceState(out: Bundle) {
        sheet?.place?.let { out.putInt(PLACE, it) }
        super.onSaveInstanceState(out)
    }

    override fun onDestroy() {
        sheet?.dismiss()
        sheet = null
        super.onDestroy()
    }

    private companion object { const val PLACE = "place" }
}
