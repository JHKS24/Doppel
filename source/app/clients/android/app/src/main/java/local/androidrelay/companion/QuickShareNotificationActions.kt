package local.androidrelay.companion

import local.androidrelay.companion.UiText

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.util.Log
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import local.androidrelay.companion.adb.ConnectionDebugging
import local.androidrelay.companion.product.ConnectionActionReceiver
import local.androidrelay.companion.product.PhoneOff
import local.androidrelay.companion.product.PhoneOffActivity
import local.androidrelay.companion.product.ProductConnectionActions
import local.androidrelay.companion.product.ProductRuntime
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductType
import local.androidrelay.companion.bridge.NativeLANNetwork
import local.androidrelay.companion.bridge.NativeLANRuntime
import local.androidrelay.companion.relay.PathManager
import local.androidrelay.companion.relay.RelayPhoneSessions

object QuickShareNotificationActions {
    enum class Mode { ACTIVE, DISCONNECTED, PAUSED, OFF }

    private enum class Toggle(val cell: Int, val icon: Int, val title: Int, val labelOn: Int, val labelOff: Int,
                              val iconOn: Int, val iconOff: Int, val shortName: String, val fullName: String,
                              val scope: ConnectionDebugging.Scope) {
        WIRELESS(R.id.notification_wireless, R.id.notification_wireless_icon, R.id.notification_wireless_title,
            R.id.notification_wireless_label_on, R.id.notification_wireless_label_off,
            R.drawable.ic_notification_wireless_on, R.drawable.ic_notification_wireless_off, "무선", "무선 디버깅",
            ConnectionDebugging.Scope.WIRELESS),
        USB(R.id.notification_usb, R.id.notification_usb_icon, R.id.notification_usb_title,
            R.id.notification_usb_label_on, R.id.notification_usb_label_off,
            R.drawable.ic_notification_usb_on, R.drawable.ic_notification_usb_off, "USB", "USB 디버깅",
            ConnectionDebugging.Scope.USB),
    }

    fun mode(context: Context): Mode = ProductSettings(context).let {
        mode(ProductConnectionActions.state(it.connectionEnabled, it.pausedUntil, System.currentTimeMillis(), offUntilMs = it.offUntil))
    }

    internal fun mode(state: ProductConnectionActions.State): Mode = when (state) {
        ProductConnectionActions.State.OFF -> Mode.OFF
        ProductConnectionActions.State.DISCONNECTED -> Mode.DISCONNECTED
        ProductConnectionActions.State.PAUSED -> Mode.PAUSED
        else -> Mode.ACTIVE
    }

    internal fun connectLabel(mode: Mode) = when (mode) {
        Mode.DISCONNECTED -> ProductConnectionActions.label(ProductConnectionActions.Action.CONNECT)
        Mode.PAUSED -> ProductConnectionActions.label(ProductConnectionActions.Action.RESUME)
        Mode.OFF -> UiText.text("켜기")
        Mode.ACTIVE -> ""
    }

    fun route(): String? {
        val paths = RelayPhoneSessions.current()?.paths ?: return null
        val kind = paths.kind
        return route(kind, if (kind == PathManager.Kind.LAN) NativeLANRuntime.networkFor(paths.current) else NativeLANNetwork.NETWORK)
    }

    internal fun route(kind: PathManager.Kind?, network: NativeLANNetwork): String? = when (kind) {
        PathManager.Kind.USB -> UiText.text("USB로 연결됨")
        PathManager.Kind.LAN -> UiText.text(network.connected)
        PathManager.Kind.WIRELESS_ADB -> UiText.text("무선 디버깅으로 연결됨")
        PathManager.Kind.RELAY_DIRECT, PathManager.Kind.RELAY_WSS -> UiText.text("인터넷으로 연결됨")
        null -> null
    }

    data class Status(val name: String, val detail: String? = null, val text: String = listOfNotNull(name, detail).joinToString(", "))

    fun status(title: String, route: String?, otherMacs: Int = RelayPhoneSessions.connectedMacCount() - 1): Status {
        val others = if (otherMacs > 0) UiText.format("외 {0}대", otherMacs) else null
        val named = if (otherMacs > 0) UiText.format("{0} 외 {1}대", title, otherMacs) else title
        val english = UiText.language == "en"
        val separator = if (english) " " else ", "
        val path = if (english) route?.replaceFirstChar { it.lowercase() } else route
        return Status(title, listOfNotNull(others, path).joinToString(separator).ifEmpty { null },
            listOfNotNull(named, path).joinToString(separator))
    }

    fun stateKey(context: Context, status: Status, mode: Mode = mode(context)): String =
        stateKey(status, mode, ConnectionDebugging.fingerprint(context),
            context.getSystemService(NotificationManager::class.java).areNotificationsEnabled())

    internal fun stateKey(status: Status, mode: Mode, controls: String, enabled: Boolean): String =
        if (!enabled) "" else "${status.text}|$mode|$controls" + if (ConnectionBarUpdate.basic) "|basic" else ""

    private fun connectButton(mode: Mode) = when (mode) {
        Mode.DISCONNECTED -> UiText.text("연결하기", "접은 알림")
        Mode.PAUSED -> UiText.text("다시 연결", "접은 알림")
        else -> connectLabel(mode)
    }

    internal fun bar(context: Context, channel: String, status: Status, openApp: PendingIntent,
                     mode: Mode = mode(context)): Notification.Builder {
        val basic = ConnectionBarUpdate.basic
        val builder = ConnectionBarUpdate.builder(context, channel, basic).setContentTitle(status.text).setContentIntent(openApp)
        if (!basic) return builder
            .setStyle(Notification.DecoratedCustomViewStyle())
            .setCustomContentView(content(context, status, openApp, mode))
            .setCustomBigContentView(content(context, status, openApp, mode, big = true))
        builder.basicText()
        fun add(label: String, intent: PendingIntent) {
            builder.addAction(Notification.Action.Builder(null, label, intent).build())
        }
        if (mode == Mode.ACTIVE) {
            add(UiText.text("보내기"), sendIntent(context))
            add(UiText.text("받기", "접은 알림"), receiveIntent(context))
        } else {
            add(connectButton(mode), if (mode == Mode.OFF) turnOnIntent(context) else connectionIntent(context, false))
            add(UiText.text("열기"), openApp)
        }
        if (mode != Mode.OFF) add(UiText.text("끄기", "접은 알림"), offIntent(context))
        return builder
    }

    private fun Notification.Builder.basicText(first: String = ""): Notification.Builder {
        val text = "$first ${UiText.text("새로 설치한 뒤라 잠시 간단한 모양으로 보여요.")}".trim()
        return setContentText(text).setStyle(Notification.BigTextStyle().bigText(text))
    }

    fun content(context: Context, status: Status, openApp: PendingIntent, mode: Mode = mode(context), big: Boolean = false): RemoteViews =
        RemoteViews(context.packageName, if (big) R.layout.notification_quick_share_big else R.layout.notification_quick_share).apply {
            sizeControls(context, big)
            val ink = QuickShareInk(context, this, big)
            ink.status(status.name, status.detail)
            setTextViewText(R.id.notification_status_name, status.name)
            setTextViewText(R.id.notification_status_detail, status.detail.orEmpty())
            setViewVisibility(R.id.notification_status_detail, if (status.detail == null) View.GONE else View.VISIBLE)
            setContentDescription(R.id.notification_status, status.text)
            setOnClickPendingIntent(R.id.notification_status, openApp)
            toggle(context, ink, Toggle.WIRELESS, ConnectionDebugging.wirelessEnabled(context))
            toggle(context, ink, Toggle.USB, ConnectionDebugging.usbEnabled(context))
            action(ink, R.id.notification_send, R.id.notification_send_label, R.drawable.ic_notification_send,
                if (big) UiText.text("클립보드 보내기").replaceFirst(' ', '\n') else UiText.text("보내기"),
                UiText.text("폰 클립보드를 Mac으로 보내기"), sendIntent(context), mode == Mode.ACTIVE)
            action(ink, R.id.notification_receive, R.id.notification_receive_label, R.drawable.ic_notification_receive,
                if (big) UiText.text("클립보드 받기").replaceFirst(' ', '\n') else UiText.text("받기", "접은 알림"),
                UiText.text("Mac 클립보드를 폰으로 받기"), receiveIntent(context), mode == Mode.ACTIVE)
            val turnOn = mode == Mode.OFF
            val connectIcon = if (turnOn) R.drawable.ic_notification_power else R.drawable.ic_notification_connect
            setImageViewResource(R.id.notification_connect_icon, connectIcon)
            val connect = if (turnOn && big) UiText.text("앱 켜기") else connectLabel(mode)
            val label = if (big) connect else connectButton(mode)
            action(ink, R.id.notification_connect, R.id.notification_connect_label, connectIcon,
                label, connect,
                if (turnOn) turnOnIntent(context) else connectionIntent(context, false), mode != Mode.ACTIVE)
            action(ink, R.id.notification_open, R.id.notification_open_label, R.drawable.ic_notification_open,
                UiText.text("열기"),
                UiText.format("{0} 열기", local.androidrelay.companion.product.ProductName.app), openApp, true)
            action(ink, R.id.notification_off, R.id.notification_off_label, R.drawable.ic_notification_power,
                if (big) UiText.text("앱 끄기") else UiText.text("끄기", "접은 알림"),
                UiText.format("{0} 끄기", local.androidrelay.companion.product.ProductName.app), offIntent(context), mode != Mode.OFF)
        }

    private fun RemoteViews.sizeControls(context: Context, big: Boolean) {
        val metrics = context.resources.displayMetrics
        fun limit(size: Float, maximum: Float, vararg labels: Int) {
            val scaled = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, size, metrics)
            val upper = maximum * metrics.density
            if (scaled > upper) labels.forEach { setTextViewTextSize(it, TypedValue.COMPLEX_UNIT_PX, upper) }
        }
        if (big) {
            limit(ProductType.CAPTION, ProductType.BODY, R.id.notification_wireless_title, R.id.notification_usb_title)
            limit(ProductType.CAPTION, ProductType.VALUE,
                R.id.notification_wireless_label_on, R.id.notification_wireless_label_off,
                R.id.notification_usb_label_on, R.id.notification_usb_label_off,
                R.id.notification_send_label, R.id.notification_receive_label, R.id.notification_connect_label,
                R.id.notification_open_label, R.id.notification_off_label)
        } else limit(ProductType.CAPTION, ProductType.CAPTION, R.id.notification_status_name, R.id.notification_status_detail)
    }

    private fun toggle(context: Context, ink: QuickShareInk, toggle: Toggle, on: Boolean) = with(ink.views) {
        val name = UiText.text(toggle.fullName)
        val asset = if (on) toggle.iconOn else toggle.iconOff
        setImageViewResource(toggle.icon, asset)
        val label = if (ink.big) UiText.text(if (on) "켜짐" else "꺼짐") else UiText.text(toggle.shortName, "접은 알림")
        setTextViewText(toggle.labelOn, label); setTextViewText(toggle.labelOff, label)
        setViewVisibility(toggle.labelOn, if (on) View.VISIBLE else View.GONE)
        setViewVisibility(toggle.labelOff, if (on) View.GONE else View.VISIBLE)
        if (ink.big) {
            val title = if (UiText.language == "en") name.replaceFirst(' ', '\n') else name
            setTextViewText(toggle.title, title)
            setInt(toggle.cell, "setBackgroundResource", if (on) R.drawable.notification_chip_on else R.drawable.notification_chip_off)
            ink.tile(toggle.cell, asset, title, label)
        } else ink.action(toggle.cell, asset, label)
        setContentDescription(toggle.cell, UiText.format(if (on) "{0} 켜짐, 누르면 꺼져요" else "{0} 꺼짐, 누르면 켜져요", name))
        setOnClickPendingIntent(toggle.cell, debuggingIntent(context, toggle.scope, !on))
    }

    private fun action(ink: QuickShareInk, cell: Int, label: Int, asset: Int, text: String, description: String,
                       intent: PendingIntent, visible: Boolean) = with(ink.views) {
        setViewVisibility(cell, if (visible) View.VISIBLE else View.GONE)
        if (!visible) return@with
        setTextViewText(label, text)
        ink.action(cell, asset, text)
        setContentDescription(cell, description)
        setOnClickPendingIntent(cell, intent)
    }

    fun showDisconnected(context: Context, pauseExpired: Boolean = false) {
        if (ProductSettings(context).off) { PhoneOff.showNotice(context); return }
        val status = if (pauseExpired) Status(UiText.text("잠시 멈춤이 끝났어요. 다시 연결을 눌러 주세요"))
            else ProductRuntime.macName.ifBlank { "Mac" }.let { Status(it, UiText.text("연결 끊김"), UiText.format("{0}, 연결 끊김", it)) }
        val mode = if (pauseExpired) Mode.PAUSED else Mode.DISCONNECTED
        postStandalone(context, standaloneBuilder(context, status, UiText.format("‘{0}’ 버튼을 눌러 주세요", connectLabel(mode)), mode)
            .setAutoCancel(false).build())
    }

    fun refreshStandalone(context: Context, restoring: Boolean = false) {
        val manager = context.getSystemService(NotificationManager::class.java)
        val current = runCatching { manager.activeNotifications.firstOrNull { it.id == CONTROL_NOTIFICATION_ID }?.notification }
            .onFailure { Log.w("ConnectionBar", "Cannot read current controls", it) }.getOrNull() ?: return
        if (restoring) {
            if (current.smallIcon?.type != Icon.TYPE_BITMAP) return
            if (current.flags and Notification.FLAG_AUTO_CANCEL != 0) {
                PhoneOff.showTurnOnNotice(context)
                return
            }
        }
        val settings = ProductSettings(context)
        if (settings.off) PhoneOff.showNotice(context) else showDisconnected(context, pauseExpired = settings.connected)
    }

    fun clearDisconnected(context: Context) {
        context.getSystemService(NotificationManager::class.java).cancel(CONTROL_NOTIFICATION_ID)
    }

    internal fun standaloneBuilder(context: Context, status: Status, text: String, mode: Mode): Notification.Builder {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CONTROL_CHANNEL, UiText.text("연결 관리"), NotificationManager.IMPORTANCE_LOW).apply {
            setShowBadge(false)
        })
        val openApp = PendingIntent.getActivity(context, 735, Intent(context, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val basic = ConnectionBarUpdate.basic
        return bar(context, CONTROL_CHANNEL, status, openApp, mode)
            .apply { if (basic) basicText(if (text == status.detail) "" else "$text.") else setContentText(text) }
            .setShowWhen(false)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
    }

    internal fun postStandalone(context: Context, notification: Notification) {
        runCatching {
            context.getSystemService(NotificationManager::class.java).notify(CONTROL_NOTIFICATION_ID, notification)
            ConnectionBarUpdate.keepStandalone(context)
        }.onFailure { Log.e("ConnectionBar", "Cannot post or restore controls", it) }
    }

    internal fun connectionIntent(context: Context, connectionEnabled: Boolean): PendingIntent =
        PendingIntent.getBroadcast(context, if (connectionEnabled) 733 else 734,
            Intent(context, ConnectionActionReceiver::class.java).setAction(
                if (connectionEnabled) ConnectionActionReceiver.DISCONNECT else ConnectionActionReceiver.CONNECT),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    internal fun debuggingIntent(context: Context, scope: ConnectionDebugging.Scope, enabled: Boolean): PendingIntent {
        val action = when (scope) {
            ConnectionDebugging.Scope.ALL -> if (enabled) ConnectionActionReceiver.DEBUG_ALL_ON else ConnectionActionReceiver.DEBUG_ALL_OFF
            ConnectionDebugging.Scope.WIRELESS -> if (enabled) ConnectionActionReceiver.DEBUG_WIRELESS_ON else ConnectionActionReceiver.DEBUG_WIRELESS_OFF
            ConnectionDebugging.Scope.USB -> if (enabled) ConnectionActionReceiver.DEBUG_USB_ON else ConnectionActionReceiver.DEBUG_USB_OFF
        }
        return PendingIntent.getBroadcast(context, 736 + scope.ordinal * 2 + (if (enabled) 1 else 0),
            Intent(context, ConnectionActionReceiver::class.java).setAction(action),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    private fun sendIntent(context: Context): PendingIntent = PendingIntent.getActivity(context, 742,
        Intent(context, QuickShareActivity::class.java).setAction(QuickShareActivity.ACTION_SEND_CLIPBOARD)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private fun receiveIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(context, 743,
        Intent(context, ConnectionActionReceiver::class.java).setAction(ConnectionActionReceiver.CLIPBOARD_RECEIVE),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private fun offIntent(context: Context): PendingIntent = PendingIntent.getActivity(context, 744,
        Intent(context, PhoneOffActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    internal fun turnOnIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(context, 745,
        Intent(context, ConnectionActionReceiver::class.java).setAction(ConnectionActionReceiver.TURN_ON),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private const val CONTROL_CHANNEL = "product.connection.controls"
    private const val CONTROL_NOTIFICATION_ID = 4211
}
