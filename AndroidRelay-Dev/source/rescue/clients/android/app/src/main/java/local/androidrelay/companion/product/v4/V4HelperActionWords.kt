package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import org.json.JSONObject

internal object HelperActionWords {
    val actions = listOf(
        "mac.reconnect", "mac.refresh", "mac.connectionResume", "mac.recoverScreens", "mac.resetScreenPreparation",
        "mac.wakePhoneScreen", "mac.retryScreenCover", "mac.restartADBServer", "mac.transportSelection", "mac.autoReconnect",
        "mac.mobileScreenTransport", "mac.clearScreenNetworkChoice", "mac.mobileScreenProfile", "mac.internetScreenQuality",
        "mac.localScreenQuality", "mac.developerScreenMode", "mac.clipboardAuto", "mac.idleSleep", "mac.loginItem",
        "phone.retryRelay", "phone.resume", "phone.turnOn", "phone.adbRecover", "phone.notificationRebind", "phone.recheck",
        "phone.usbDebugging", "phone.wirelessDebugging", "phone.wirelessRestoreOnBoot", "phone.mobileData",
        "phone.pauseNotificationsOnCellular", "phone.contentSync",
    )

    fun device(action: String): HelperDevice = if (action.startsWith("phone.")) HelperDevice.PHONE else HelperDevice.MAC

    private class Once(val title: String, val question: String, val button: String, val done: String, val impact: String)

    private fun once(action: String): Once? = when (action) {
        "mac.reconnect" -> Once(UiText.text("다시 연결"), UiText.text("폰과 다시 연결할까요?"), UiText.text("다시 연결"),
            UiText.text("다시 연결됐어요"), UiText.text("연결을 끊었다가 바로 다시 이어요"))
        "mac.refresh" -> Once(UiText.text("연결 상태 다시 확인"), UiText.text("연결 상태를 다시 확인할까요?"), UiText.text("다시 확인"),
            UiText.text("연결 상태를 다시 확인했어요"), UiText.text("연결은 그대로예요"))
        "mac.connectionResume" -> Once(UiText.text("연결 다시 시작"), UiText.text("멈춘 연결을 다시 시작할까요?"), UiText.text("다시 시작"),
            UiText.text("연결을 다시 시작했어요"), UiText.text("폰의 디버깅 설정은 바꾸지 않아요"))
        "mac.recoverScreens" -> Once(UiText.text("화면 연결 복구"), UiText.text("폰 화면 연결을 복구할까요?"), UiText.text("복구"),
            UiText.text("화면 연결을 복구했어요"), UiText.text("열려 있는 폰 화면 창만 다시 연결돼요"))
        "mac.resetScreenPreparation" -> Once(UiText.text("화면 준비 다시 하기"), UiText.text("화면 준비를 처음부터 다시 할까요?"),
            UiText.text("다시 하기"), UiText.text("화면 준비를 다시 했어요"), UiText.text("다음 화면 연결이 조금 늦게 열릴 수 있어요"))
        "mac.wakePhoneScreen" -> Once(UiText.text("폰 화면 켜기"), UiText.text("폰 화면을 켤까요?"), UiText.text("켜기"),
            UiText.text("폰 화면을 켰어요"), UiText.text("잠금은 풀지 않아요"))
        "mac.retryScreenCover" -> Once(UiText.text("폰 화면 가리기 다시 시도"), UiText.text("폰 화면 가리기를 다시 시도할까요?"),
            UiText.text("다시 시도"), UiText.text("폰 화면 가리기를 다시 시도했어요"), UiText.text("폰에서 언제든 가리기를 풀 수 있어요"))
        "mac.restartADBServer" -> Once(UiText.text("ADB 서버 다시 시작"), UiText.text("ADB 서버를 다시 시작할까요?"),
            UiText.text("다시 시작"), UiText.text("ADB 서버를 다시 시작했어요"), UiText.text("USB와 무선 디버깅 연결이 잠깐 끊겨요"))
        "mac.clearScreenNetworkChoice" -> Once(UiText.text("이 네트워크의 영상 경로 선택 지우기"), UiText.text("이 네트워크의 영상 경로 선택을 삭제할까요?"),
            UiText.text("삭제"), UiText.text("이 네트워크의 영상 경로 선택을 지웠어요"), UiText.text("다음부터 이 네트워크에서도 영상 경로 설정을 따라요"))
        "phone.retryRelay" -> Once(UiText.text("지금 다시 연결"), UiText.text("폰에서 지금 다시 연결할까요?"), UiText.text("다시 연결"),
            UiText.text("폰에서 다시 연결했어요"), UiText.text("기존 연결을 해제하고 새로 연결해요. 페어링과 권한은 유지돼요."))
        "phone.resume" -> Once(UiText.text("폰에서 멈춘 연결 다시 시작"), UiText.text("폰에서 멈춘 연결을 다시 시작할까요?"), UiText.text("다시 연결"),
            UiText.text("폰에서 멈춘 연결을 다시 시작했어요"), UiText.text("멈출 때 꺼 둔 디버깅도 다시 켜질 수 있어요"))
        "phone.turnOn" -> Once(UiText.text("폰에서 다시 켜기"), UiText.text("폰에서 꺼 둔 연결을 다시 켤까요?"), UiText.text("켜기"),
            UiText.text("폰에서 다시 켰어요"), UiText.text("디버깅 설정은 바꾸지 않아요"))
        "phone.adbRecover" -> Once(UiText.text("ADB 다시 연결"), UiText.text("폰의 ADB 연결을 다시 잡을까요?"), UiText.text("다시 연결"),
            UiText.text("폰의 ADB 연결을 다시 잡았어요"), UiText.text("새 승인 창은 띄우지 않아요"))
        "phone.notificationRebind" -> Once(UiText.text("알림 다시 연결"), UiText.text("폰의 알림 연결을 다시 잡을까요?"),
            UiText.text("다시 연결"), UiText.text("알림 연결을 다시 잡았어요"), UiText.text("알림 권한은 바꾸지 않아요"))
        "phone.recheck" -> Once(UiText.text("폰 상태 다시 확인"), UiText.text("폰 상태를 다시 확인할까요?"), UiText.text("다시 확인"),
            UiText.text("다시 확인을 요청했어요."), UiText.text("설정은 바꾸지 않아요"))
        else -> null
    }

    private fun settingTitle(action: String): String? = when (action) {
        "mac.transportSelection" -> UiText.text("연결 방식")
        "mac.autoReconnect" -> UiText.text("자동 다시 연결")
        "mac.mobileScreenTransport" -> UiText.text("영상 경로")
        "mac.mobileScreenProfile" -> UiText.text("화면 전송")
        "mac.internetScreenQuality" -> UiText.text("인터넷 화질")
        "mac.localScreenQuality" -> UiText.text("USB 및 Wi-Fi 화질")
        "mac.developerScreenMode" -> UiText.text("화면 연결 방식")
        "mac.clipboardAuto" -> UiText.text("클립보드 자동 공유")
        "mac.idleSleep" -> UiText.text("조작 없으면 다시 가리기")
        "mac.loginItem" -> UiText.text("로그인 시 시작")
        "phone.usbDebugging" -> UiText.text("USB 디버깅")
        "phone.wirelessDebugging" -> UiText.text("무선 디버깅")
        "phone.wirelessRestoreOnBoot" -> UiText.text("폰 재시작 후 무선 디버깅 자동 복원")
        "phone.mobileData" -> UiText.text("인터넷으로 연결")
        "phone.pauseNotificationsOnCellular" -> UiText.text("모바일 데이터에서는 알림 멈춤")
        "phone.contentSync" -> UiText.text("미리 받아 둘 것")
        else -> null
    }

    fun title(action: String): String = once(action)?.title ?: settingTitle(action) ?: action

    private fun number(value: Any?): Int? = (value as? Number)?.toInt()

    fun value(action: String, value: Any?): String {
        if (value is Boolean) return UiText.text(if (value) "켜짐" else "꺼짐")
        val group = value as? JSONObject
        when (action) {
            "mac.transportSelection" -> return UiText.text(when (value) {
                "localOnly" -> "USB나 같은 Wi-Fi만"
                "directOnly" -> "인터넷만"
                else -> "자동, 안정 우선"
            })
            "mac.mobileScreenTransport" -> return UiText.text(when (value) {
                "realtime" -> "실시간 영상"
                "directStream" -> "빠름(직접 연결)"
                "relay" -> "안정(서버 경유)"
                else -> "자동"
            })
            "mac.mobileScreenProfile" -> return UiText.text(when (value) {
                "saver" -> "절약"
                "balanced" -> "균형"
                "responsive" -> "반응 우선"
                "quality" -> "고화질"
                "custom" -> "직접 설정"
                else -> "자동"
            })
            "mac.internetScreenQuality", "mac.localScreenQuality" -> {
                val size = number(group?.opt("size"))
                val bitrate = number(group?.opt("bitrate"))
                val fps = number(group?.opt("fps"))
                if (size != null && bitrate != null && fps != null) {
                    val codec = if (group?.opt("codec") == "h265") "H.265" else "H.264"
                    return UiText.format("{0}픽셀, {1}Mbps, {2}fps, {3}", size, bitrate, fps, codec)
                }
            }
            "mac.developerScreenMode" -> return UiText.text(if (value == "wirelessADB") "무선 ADB 직결" else "자동")
            "mac.clipboardAuto" -> if (group != null) {
                if (!group.optBoolean("automatic")) return UiText.text("자동 동기화, 꺼짐")
                return UiText.text(when (group.optBoolean("macToPhone") to group.optBoolean("phoneToMac")) {
                    true to false -> "자동 동기화, Mac → 폰"
                    false to true -> "자동 동기화, 폰 → Mac"
                    else -> "자동 동기화, 양방향"
                })
            }
            "mac.idleSleep" -> number(value)?.let { minutes ->
                return if (minutes == 0) UiText.text("끄기") else UiText.format("{0}분", minutes)
            }
            "phone.contentSync" -> if (group != null) {
                if (!group.optBoolean("automatic")) return UiText.text("꺼짐")
                val parts = mutableListOf(UiText.text("켜짐"))
                if (group.optBoolean("cellular")) parts += UiText.text("모바일 데이터에서도 받기")
                if (group.optBoolean("metered")) parts += UiText.text("핫스팟과 데이터 제한 Wi-Fi에서도 받기")
                return parts.joinToString(", ")
            }
        }
        return HelperEngineMapping.scalar(value)
    }

    fun proposalTitle(action: String, setting: Any?): String {
        once(action)?.let { return it.title }
        val name = title(action)
        if (setting is Boolean) return UiText.format(if (setting) "{0} 켜기" else "{0} 끄기", name)
        return UiText.format("{0}: {1}", name, value(action, setting))
    }

    fun preview(action: String, current: Any?, next: Any?): HelperChangePreview {
        once(action)?.let { return HelperChangePreview(it.question, "", "", it.impact, it.button) }
        val name = HelperEngineWords.objectOf(title(action))
        val now = if (current == null || current == JSONObject.NULL) UiText.text("모름") else value(action, settingValue(action, current))
        if (next is Boolean) {
            return HelperChangePreview(UiText.format(if (next) "{0} 켤까요?" else "{0} 끌까요?", name), now, value(action, next),
                impact(action, next), UiText.text(if (next) "켜기" else "끄기"))
        }
        return HelperChangePreview(UiText.format("{0} 바꿀까요?", name), now, value(action, next), impact(action, next), UiText.text("바꾸기"))
    }

    fun settingValue(action: String, bundle: Any?): Any? {
        val root = bundle as? JSONObject ?: return null
        val values = root.optJSONObject("values") ?: root
        fun field(key: String): Any? = values.opt(key)?.takeIf { it != JSONObject.NULL }
        return when (action) {
            "mac.transportSelection" -> {
                val automatic = values.opt("automaticTransport") as? Boolean ?: return null
                when {
                    automatic -> "automaticStable"
                    values.opt("connectionMode") == "local" -> "localOnly"
                    else -> "directOnly"
                }
            }
            "mac.autoReconnect", "mac.developerScreenMode", "mac.idleSleep", "phone.mobileData", "phone.pauseNotificationsOnCellular" -> field("value")
            "mac.mobileScreenTransport" -> field("transport")
            "mac.mobileScreenProfile" -> field("profile")
            "mac.loginItem" -> field("requestedEnabled")
            "phone.usbDebugging" -> field("usb")
            "phone.wirelessDebugging" -> field("wireless")
            "phone.wirelessRestoreOnBoot" -> field("consent")
            "mac.internetScreenQuality", "mac.localScreenQuality" -> {
                val keys = listOf("size", "bitrate", "fps", "codec")
                if (keys.any { field(it) == null }) null else JSONObject().also { result -> keys.forEach { result.put(it, values.opt(it)) } }
            }
            "mac.clipboardAuto", "phone.contentSync" -> values
            else -> null
        }
    }

    fun impact(action: String, setting: Any?): String {
        once(action)?.let { return it.impact }
        val on = setting == true
        return when (action) {
            "mac.transportSelection" -> UiText.text("연결이 한 번 끊겼다가 다시 이어져요")
            "mac.autoReconnect" -> UiText.text(if (on) "연결이 끊기면 저절로 다시 이어요" else "끊기면 직접 다시 연결해야 해요")
            "mac.mobileScreenTransport", "mac.mobileScreenProfile", "mac.internetScreenQuality", "mac.localScreenQuality" ->
                UiText.text("다음 화면 연결부터 적용돼요")
            "mac.developerScreenMode" -> UiText.text("화면 연결만 다시 시작돼요")
            "mac.clipboardAuto" -> UiText.text("복사한 글과 사진이 오가는 방향이 바뀌어요")
            "mac.idleSleep" -> UiText.text("조작이 없을 때 폰 화면을 다시 가리는 시간이 바뀌어요")
            "mac.loginItem" -> UiText.text(if (on) "Mac에 로그인하면 앱이 열려요" else "로그인해도 앱이 열리지 않아요")
            "phone.usbDebugging", "phone.wirelessDebugging" ->
                UiText.text(if (on) "폰에서 허용 창이 뜰 수 있어요" else "이 디버깅 연결로 쓰던 화면과 셸이 끊겨요")
            "phone.wirelessRestoreOnBoot" -> UiText.text("폰을 다시 켠 뒤의 동작만 바뀌어요")
            "phone.mobileData" -> UiText.text(if (on) "같은 Wi-Fi가 아니어도 연결을 유지해요" else "USB나 같은 Wi-Fi에서만 연결돼요")
            "phone.pauseNotificationsOnCellular" ->
                UiText.text(if (on) "모바일 데이터일 때 알림 업데이트 안 함, Wi-Fi에서 자동 재개" else "모바일 데이터에서도 알림이 와요")
            "phone.contentSync" -> UiText.text("목록과 미리보기를 자동으로 내려받는 조건이 바뀌어요")
            else -> ""
        }
    }

    fun done(action: String, setting: Any?, automatic: Boolean): String {
        once(action)?.let { return if (automatic) UiText.format("자동으로: {0}", it.done) else it.done }
        val name = HelperEngineWords.objectOf(title(action))
        if (setting is Boolean) {
            return UiText.format(when {
                setting && !automatic -> "{0} 켰어요"
                !setting && !automatic -> "{0} 껐어요"
                setting -> "{0} 자동으로 켰어요"
                else -> "{0} 자동으로 껐어요"
            }, name)
        }
        val target = HelperEngineWords.toward(value(action, setting))
        return UiText.format(if (automatic) "{0} 자동으로 {1} 바꿨어요" else "{0} {1} 바꿨어요", name, target)
    }

    fun notNow(action: String): String = when (action) {
        "mac.autoReconnect" -> "연결 방식이 자동일 때는 바꿀 수 없어요. 늘 저절로 다시 연결해요"
        "mac.wakePhoneScreen" -> "폰 화면을 켜지 못했어요. 연결을 확인해 주세요"
        "mac.refresh" -> "폰이 답하지 않아 연결 상태를 확인하지 못했어요"
        "mac.recoverScreens", "mac.resetScreenPreparation" -> "열려 있는 폰 화면이 없어요"
        else -> "지금은 적용할 수 없어요"
    }

    fun outcome(action: String, setting: Any?, row: JSONObject, automatic: Boolean): Pair<String, String?>? {
        val verification = (row.opt("verification") as? String) ?: "notRequested"
        val completion = (row.opt("completion") as? String) ?: "confirmed"
        val checked = verification == "passed"
        val unchanged = (row.opt("state") as? String) == "noOp"
        if (unchanged && completion == "confirmed") return UiText.text("이미 그렇게 되어 있어요") to null
        if (unchanged && !checked) return null
        if (checked || completion == "confirmed" && (once(action) == null || verification == "notRequested")) {
            val observed = if (checked) setting else settingValue(action, row.opt("observedAfter")) ?: setting
            return done(action, observed, automatic) to effect(action, observed)
        }
        if (once(action) == null && completion == "partial" && verification == "notRequested") return null
        val asked = UiText.format("{0} 요청했어요", HelperEngineWords.objectOf(proposalTitle(action, setting)))
        return (if (automatic) UiText.format("자동으로: {0}", asked) else asked) to
            if (completion == "pendingExternal") UiText.text("Mac의 시스템 설정에서 허용이 필요해요.") else once(action)?.impact
    }

    fun effect(action: String, setting: Any?): String? = impact(action, setting).ifEmpty { null }

    fun change(action: String, before: Any?, after: Any?): String? {
        if (once(action) != null) return null
        val next = settingValue(action, after) ?: (after as? Boolean) ?: return null
        val nextText = value(action, next)
        val previous = settingValue(action, before)
        if (previous != null) {
            val previousText = value(action, previous)
            if (previousText != nextText) return UiText.format("{0} → {1}", previousText, nextText)
        }
        return HelperEngineWords.toward(nextText)
    }

    fun debugChange(action: String, observedAfter: JSONObject?, effects: JSONObject?): Pair<String, Boolean>? {
        val moved: List<Pair<String, Boolean>> = when (action) {
            "phone.usbDebugging", "phone.wirelessDebugging" ->
                listOfNotNull((settingValue(action, observedAfter) as? Boolean)?.let { title(action) to it })
            else -> {
                val before = effects?.optJSONObject("before")?.optJSONObject("debugging")
                val after = effects?.optJSONObject("after")?.optJSONObject("debugging")
                listOf("usb" to "phone.usbDebugging", "wireless" to "phone.wirelessDebugging").mapNotNull { (key, kind) ->
                    val was = before?.opt(key) as? Boolean
                    val now = after?.opt(key) as? Boolean
                    if (was == null || now == null || was == now) null else title(kind) to now
                }
            }
        }
        if (moved.isEmpty()) return null
        val on = moved.any { it.second }
        val names = moved.filter { it.second == on }.map { it.first }
        return (if (names.size == 2) UiText.format("{0}, {1}", names[0], names[1]) else names[0]) to on
    }
}
