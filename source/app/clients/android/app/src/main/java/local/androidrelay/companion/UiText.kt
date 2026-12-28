package local.androidrelay.companion

import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.sharing.PhoneVolumes
import android.app.Activity
import android.app.Application
import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.os.Build
import android.os.LocaleList
import org.json.JSONObject
import java.util.Locale

object UiText {
    const val permissionLaunchFailedKey = "Android 권한 요청 또는 설정 화면을 열지 못했어요. 현재 버튼으로 다시 시도하거나, 폰 설정 > 애플리케이션 > {0}에서 권한을 확인해 주세요."
    private const val legacyPermissionLaunchFailedKey = "Android 권한 요청 또는 설정 화면을 열지 못했어요. 현재 버튼으로 다시 시도하거나, 휴대폰 설정 > 앱 > Android Relay에서 권한을 확인해 주세요."
    private const val preferences = "interface_language"
    @Volatile private var table: Map<String, String> = emptyMap()
    @Volatile var language: String = "ko"
        private set
    internal fun migrateLanguage(context: Context) {
        if (Build.VERSION.SDK_INT < 33) return
        val prefs = context.getSharedPreferences(preferences, Context.MODE_PRIVATE)
        val legacy = prefs.getString("language", null) ?: return
        val manager = context.getSystemService(LocaleManager::class.java)
        LocaleSelection.migrate(manager.applicationLocales.toLanguageTags(), legacy,
            { manager.applicationLocales = LocaleList.forLanguageTags(it) },
            { prefs.edit().remove("language").apply() })
    }
    fun initialize(context: Context) {
        val applicationLanguages = if (Build.VERSION.SDK_INT >= 33)
            context.getSystemService(LocaleManager::class.java).applicationLocales.toLanguageTags() else null
        language = LocaleSelection.choose(applicationLanguages, android.content.res.Resources.getSystem().configuration.locales[0]?.toLanguageTag()) {
            context.getSharedPreferences(preferences, Context.MODE_PRIVATE).getString("language", null)
        }
        if (table.isNotEmpty()) return
        synchronized(this) {
            if (table.isNotEmpty()) return
            val fromAssets = try {
                val json = JSONObject(context.assets.open("localization/en.json").bufferedReader().use { it.readText() })
                json.keys().asSequence().associateWith { json.getString(it) }
            } catch (_: java.io.IOException) { emptyMap() }
            val english = context.createConfigurationContext(Configuration(context.resources.configuration).apply {
                setLocale(Locale.ENGLISH)
            })
            table = fromAssets + mapOf(
                "정확한 알람을 허용하지 않아 정한 시각보다 늦게 켜질 수 있어요." to english.getString(R.string.phone_off_inexact),
                "{0}보다 늦게 켜질 수 있어요." to english.getString(R.string.phone_off_delayed),
                "디스크 읽기" to english.getString(R.string.resource_disk_read),
                "디스크 쓰기" to english.getString(R.string.resource_disk_write),
                "측정 합계" to english.getString(R.string.resource_io_measured_total),
                "앱 디스크 읽기/쓰기 사용량을 읽지 못했어요" to english.getString(R.string.resource_io_unavailable),
                "선택한 권한을 찾지 못했어요. 설정의 ‘Mac에서 쓰는 기능’에서 쓸 기능을 골라 주세요." to english.getString(R.string.permission_selection_unknown),
                "설정의 ‘Mac에서 쓰는 기능’에서 그 기능을 열고 설정이나 승인 버튼을 눌러 주세요." to english.getString(R.string.permission_selection_separate),
                "앱 권한을 확인했어요. 화면 공유 승인과 ADB 페어링은 Mac에서 쓰는 기능 > 폰 화면에서 따로 해 주세요." to english.getString(R.string.permission_check_complete),
                "이 기능의 일반 앱 권한은 이미 허용됐어요. 기능 켜기, 화면 공유 승인과 ADB 설정은 별도예요." to english.getString(R.string.permission_already_granted),
                permissionLaunchFailedKey to english.getString(R.string.permission_launch_failed),
                "아직 이 권한이 허용되지 않았어요. 다시 시도를 누르거나 건너뛰기를 선택해 주세요." to english.getString(R.string.permission_denied),
                "아직 허용되지 않았고 Android가 요청 창을 다시 표시하지 않을 수 있어요. ‘앱 설정 열기’에서 이 권한을 허용한 뒤 돌아와 주세요." to english.getString(R.string.permission_settings_required),
                "앱 설정 열기" to english.getString(R.string.permission_open_app_settings),
                "권한 요청이 진행 중이에요. Android 확인을 마친 뒤 다시 선택해 주세요." to english.getString(R.string.permission_request_pending),
                "설정이나 승인 화면을 열지 못했어요. 다시 시도하거나 설정의 ‘Mac에서 쓰는 기능’에서 직접 열어 주세요." to english.getString(R.string.permission_feature_launch_failed),
                "보기 전용 화면 공유는 Android 12 이상에서 지원해요. 일반 앱 권한을 허용해도 이 제한은 바뀌지 않아요." to english.getString(R.string.capture_unsupported),
                "Mac에서 쓰는 기능 > 폰 화면을 켜고 화면 공유 승인을 눌러 주세요." to english.getString(R.string.capture_opt_in_required),
                "연결을 잠시 멈췄어요. 다시 연결한 뒤 화면 공유 승인을 눌러 주세요." to english.getString(R.string.capture_connection_paused),
                "이미 화면 공유를 승인했어요. Mac에서 폰 화면을 열어 주세요." to english.getString(R.string.capture_already_ready),
                "화면 보기는 폰 승인이 필요하고 보기만 가능해요. 직접 조작하려면 별도 연결 설정이 필요해요." to english.getString(R.string.capture_scope),
                "화면 공유 승인과 ADB 설정은 별도예요." to english.getString(R.string.permission_check_scope),
            )
        }
    }
    internal fun acceptLanguage(value: String) {
        require(value in setOf("ko", "en"))
        language = value
    }
    fun text(key: String): String {
        if (key == legacyPermissionLaunchFailedKey) return format(permissionLaunchFailedKey, RelayIdentity.displayName)
        if (key == "이 파일 형식은 도우미에게 보낼 수 없어요.") return text("이 파일 형식은 Dopp에게 보낼 수 없어요.")
        if (key == "OpenAI가 웹 검색 요청을 받지 않아 질문을 마치지 못했어요. 도우미 설정의 ‘웹 검색’을 끄고 다시 물어봐 주세요.")
            return text("OpenAI가 웹 검색 요청을 받지 않아 질문을 마치지 못했어요. Dopp 설정의 ‘웹 검색’을 끄고 다시 물어봐 주세요.")
        return if (language == "en") table[key] ?: key else key
    }
    internal fun english(key: String): String? = table[key]
    fun text(key: String, meaning: String): String = if (language == "en") table["$key|$meaning"] ?: text(key) else key
    fun format(key: String, vararg arguments: Any?): String =
        Regex("\\{([0-9]+)\\}").replace(counted(key, arguments.firstOrNull())) { match ->
            arguments.getOrNull(match.groupValues[1].toInt())?.toString() ?: match.value
        }
    private fun counted(key: String, first: Any?): String =
        table["$key|one"]?.takeIf { language == "en" && first?.toString() == "1" } ?: text(key)
    fun wrap(context: Context): Context {
        initialize(context)
        val configuration = Configuration(context.resources.configuration)
        configuration.setLocale(Locale.forLanguageTag(language))
        AppAppearance.apply(context, configuration)
        return context.createConfigurationContext(configuration)
    }
    fun select(activity: Activity, value: String) {
        require(value == "ko" || value == "en")
        if (value == language) return
        language = value
        if (Build.VERSION.SDK_INT >= 33) {
            activity.getSystemService(LocaleManager::class.java).applicationLocales = LocaleList.forLanguageTags(value)
        } else {
            activity.getSharedPreferences(preferences, Context.MODE_PRIVATE).edit().putString("language", value).apply()
            activity.recreate()
        }
        local.androidrelay.companion.guard.GuardClient.callAsync(activity.applicationContext, "languageChanged", value)
    }
    fun choose(activity: Activity) {
        ProductComponents(activity).choices(text("앱 언어"), listOf("한국어", "English"), if (language == "ko") 0 else 1) {
            select(activity, if (it == 0) "ko" else "en")
        }
    }
}

object AppAppearance {
    const val SYSTEM = "system"
    const val LIGHT = "light"
    const val DARK = "dark"
    private const val preferences = "interface_appearance"
    private const val key = "appearance"

    fun current(context: Context): String =
        context.getSharedPreferences(preferences, Context.MODE_PRIVATE).getString(key, SYSTEM)
            ?.takeIf { it == LIGHT || it == DARK } ?: SYSTEM

    fun label(value: String): String = when (value) {
        LIGHT -> UiText.text("밝게")
        DARK -> UiText.text("어둡게")
        else -> UiText.text("시스템")
    }

    fun apply(context: Context, configuration: Configuration) {
        val night = when (current(context)) {
            LIGHT -> Configuration.UI_MODE_NIGHT_NO
            DARK -> Configuration.UI_MODE_NIGHT_YES
            else -> return
        }
        configuration.uiMode = (configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or night
    }

    fun select(activity: Activity, value: String) {
        require(value == SYSTEM || value == LIGHT || value == DARK)
        if (value == current(activity)) return
        activity.getSharedPreferences(preferences, Context.MODE_PRIVATE).edit().putString(key, value).apply()
        activity.recreate()
    }
}

class RelayApplication : Application() {
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        UiText.initialize(this)
    }
    internal val reverseScreen by lazy { local.androidrelay.companion.relay.ReverseScreenClient() }
    override fun onCreate() {
        super.onCreate()
        ConnectionBarUpdate.install(this)
        if (Application.getProcessName() == packageName) {
            UiText.migrateLanguage(this)
            PhoneVolumes.observe(this, ProductSignals::volumesChanged)
        }
        UiText.initialize(this)
        local.androidrelay.companion.maccontrol.MacFindRuntime.install(this)
        local.androidrelay.companion.product.ProductTrackpadPorts.create = { local.androidrelay.companion.product.ProductMacTrackpadPort() }
        registerActivityLifecycleCallbacks(local.androidrelay.companion.product.ProductAppLifecycle(this))
        local.androidrelay.companion.product.ProductResourceMonitor.initialize(this)
        local.androidrelay.companion.product.v4.V4HelperAdapter.install(this)
        if (local.androidrelay.companion.helper.HelperRuntime.permitsProcess(Application.getProcessName(), packageName)) local.androidrelay.companion.product.v4.V4PhotoBatches.restore(this)
    }
}

open class LocalizedActivity : Activity() {
    override fun attachBaseContext(base: Context) { super.attachBaseContext(UiText.wrap(base)) }

    private val isNight get() = darkSurface ||
        resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES

    protected open val darkSurface: Boolean get() = false

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        theme.applyStyle(if (isNight) R.style.Overlay_AndroidRelay_Dark else R.style.Overlay_AndroidRelay_Light, true)
        super.onCreate(savedInstanceState)
    }

    override fun onPostCreate(savedInstanceState: android.os.Bundle?) {
        super.onPostCreate(savedInstanceState)
        applySystemBarIcons()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        applySystemBarIcons()
    }

    private fun applySystemBarIcons() {
        val light = !isNight
        if (Build.VERSION.SDK_INT >= 30) {
            val mask = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or
                android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS
            window.insetsController?.setSystemBarsAppearance(if (light) mask else 0, mask)
        } else {
            @Suppress("DEPRECATION")
            val decor = window.decorView
            @Suppress("DEPRECATION")
            var flags = decor.systemUiVisibility
            @Suppress("DEPRECATION")
            val bits = android.view.View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or android.view.View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
            flags = if (light) flags or bits else flags and bits.inv()
            @Suppress("DEPRECATION")
            decor.systemUiVisibility = flags
        }
    }
}
