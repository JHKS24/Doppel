import AndroidRelayCore
import Foundation

enum HelperActionWords {
    static let actions = [
        "mac.reconnect", "mac.refresh", "mac.connectionResume", "mac.recoverScreens", "mac.resetScreenPreparation",
        "mac.wakePhoneScreen", "mac.retryScreenCover", "mac.restartADBServer", "mac.transportSelection",
        "mac.autoReconnect",
        "mac.mobileScreenTransport", "mac.clearScreenNetworkChoice", "mac.mobileScreenProfile",
        "mac.internetScreenQuality",
        "mac.localScreenQuality", "mac.developerScreenMode", "mac.clipboardAuto", "mac.idleSleep", "mac.loginItem",
        "phone.retryRelay", "phone.resume", "phone.turnOn", "phone.adbRecover", "phone.notificationRebind",
        "phone.recheck",
        "phone.usbDebugging", "phone.wirelessDebugging", "phone.wirelessRestoreOnBoot", "phone.mobileData",
        "phone.pauseNotificationsOnCellular", "phone.contentSync",
    ]

    static func device(_ action: String) -> HelperDevice { action.hasPrefix("phone.") ? .phone : .mac }

    private struct Once {
        let title: String
        let question: String
        let button: String
        let done: String
        let impact: String
    }

    private static func once(_ action: String) -> Once? {
        switch action {
        case "mac.reconnect":
            return Once(
                title: L10n.render("다시 연결"), question: L10n.render("폰과 다시 연결할까요?"), button: L10n.render("다시 연결"),
                done: L10n.render("다시 연결했어요"), impact: L10n.render("연결을 끊었다가 바로 다시 이어요"))
        case "mac.refresh":
            return Once(
                title: L10n.render("연결 상태 새로고침"), question: L10n.render("연결 상태를 새로 읽을까요?"), button: L10n.render("새로고침"),
                done: L10n.render("연결 상태를 새로 읽었어요"), impact: L10n.render("연결은 그대로예요"))
        case "mac.connectionResume":
            return Once(
                title: L10n.render("연결 다시 시작"), question: L10n.render("멈춘 연결을 다시 시작할까요?"), button: L10n.render("다시 시작"),
                done: L10n.render("연결을 다시 시작했어요"), impact: L10n.render("폰의 디버깅 설정은 바꾸지 않아요"))
        case "mac.recoverScreens":
            return Once(
                title: L10n.render("화면 연결 복구"), question: L10n.render("폰 화면 연결을 다시 잡을까요?"), button: L10n.render("복구"),
                done: L10n.render("화면 연결을 다시 잡았어요"), impact: L10n.render("열려 있는 폰 화면 창만 다시 연결돼요"))
        case "mac.resetScreenPreparation":
            return Once(
                title: L10n.render("화면 준비 다시 하기"), question: L10n.render("화면 준비를 처음부터 다시 할까요?"),
                button: L10n.render("다시 하기"), done: L10n.render("화면 준비를 다시 했어요"),
                impact: L10n.render("다음 화면 연결이 조금 늦게 열릴 수 있어요"))
        case "mac.wakePhoneScreen":
            return Once(
                title: L10n.render("폰 화면 켜기"), question: L10n.render("폰 화면을 켤까요?"), button: L10n.render("켜기"),
                done: L10n.render("폰 화면을 켰어요"), impact: L10n.render("잠금은 풀지 않아요"))
        case "mac.retryScreenCover":
            return Once(
                title: L10n.render("폰 화면 가리기 다시 시도"), question: L10n.render("폰 화면 가리기를 다시 시도할까요?"),
                button: L10n.render("다시 시도"), done: L10n.render("폰 화면 가리기를 다시 시도했어요"),
                impact: L10n.render("폰에서 언제든 가리기를 풀 수 있어요"))
        case "mac.restartADBServer":
            return Once(
                title: L10n.render("ADB 서버 다시 시작"), question: L10n.render("ADB 서버를 다시 시작할까요?"),
                button: L10n.render("다시 시작"), done: L10n.render("ADB 서버를 다시 시작했어요"),
                impact: L10n.render("USB와 무선 디버깅 연결이 잠깐 끊겨요"))
        case "mac.clearScreenNetworkChoice":
            return Once(
                title: L10n.render("이 네트워크 선택 지우기"), question: L10n.render("이 네트워크의 영상 경로 선택을 지울까요?"),
                button: L10n.render("지우기"), done: L10n.render("이 네트워크 선택을 지웠어요"),
                impact: L10n.render("다음부터 이 네트워크에서도 영상 경로 설정을 따라요"))
        case "phone.retryRelay":
            return Once(
                title: L10n.render("지금 다시 연결"), question: L10n.render("폰에서 지금 다시 연결할까요?"),
                button: L10n.render("다시 연결"), done: L10n.render("폰에서 다시 연결했어요"),
                impact: L10n.render("기존 연결을 해제하고 새로 연결해요. 페어링과 권한은 유지돼요."))
        case "phone.resume":
            return Once(
                title: L10n.render("폰에서 멈춘 연결 다시 시작"), question: L10n.render("폰에서 멈춘 연결을 다시 시작할까요?"),
                button: L10n.render("다시 연결"), done: L10n.render("폰에서 멈춘 연결을 다시 시작했어요"),
                impact: L10n.render("멈출 때 꺼 둔 디버깅도 다시 켜질 수 있어요"))
        case "phone.turnOn":
            return Once(
                title: L10n.render("폰에서 다시 켜기"), question: L10n.render("폰에서 꺼 둔 연결을 다시 켤까요?"),
                button: L10n.render("켜기"),
                done: L10n.render("폰에서 다시 켰어요"), impact: L10n.render("디버깅 설정은 바꾸지 않아요"))
        case "phone.adbRecover":
            return Once(
                title: L10n.render("ADB 다시 연결"), question: L10n.render("폰의 ADB 연결을 다시 잡을까요?"),
                button: L10n.render("다시 연결"),
                done: L10n.render("폰의 ADB 연결을 다시 잡았어요"), impact: L10n.render("새 승인 창은 띄우지 않아요"))
        case "phone.notificationRebind":
            return Once(
                title: L10n.render("알림 연결 다시 잡기"), question: L10n.render("폰의 알림 연결을 다시 잡을까요?"),
                button: L10n.render("다시 잡기"), done: L10n.render("알림 연결을 다시 잡았어요"), impact: L10n.render("알림 권한은 바꾸지 않아요")
            )
        case "phone.recheck":
            return Once(
                title: L10n.render("폰 상태 다시 확인"), question: L10n.render("폰이 상태를 다시 확인할까요?"),
                button: L10n.render("다시 확인"), done: L10n.render("다시 확인을 요청했어요."), impact: L10n.render("설정은 바꾸지 않아요"))
        default:
            return nil
        }
    }

    private static func settingTitle(_ action: String) -> String? {
        switch action {
        case "mac.transportSelection": return L10n.render("연결 방식")
        case "mac.autoReconnect": return L10n.render("자동 다시 연결")
        case "mac.mobileScreenTransport": return L10n.render("영상 경로")
        case "mac.mobileScreenProfile": return L10n.render("화면 전송")
        case "mac.internetScreenQuality": return L10n.render("인터넷 화질")
        case "mac.localScreenQuality": return L10n.render("USB 및 Wi-Fi 화질")
        case "mac.developerScreenMode": return L10n.render("화면 연결 방식")
        case "mac.clipboardAuto": return L10n.render("클립보드 자동 공유")
        case "mac.idleSleep": return L10n.render("조작 없으면 다시 가리기")
        case "mac.loginItem": return L10n.render("로그인 시 시작")
        case "phone.usbDebugging": return L10n.render("USB 디버깅")
        case "phone.wirelessDebugging": return L10n.render("무선 디버깅")
        case "phone.wirelessRestoreOnBoot": return L10n.render("폰 재시작 후 무선 디버깅 자동 복원")
        case "phone.mobileData": return L10n.render("인터넷으로 연결")
        case "phone.pauseNotificationsOnCellular": return L10n.render("모바일 데이터에서는 알림 멈춤")
        case "phone.contentSync": return L10n.render("미리 받아 둘 것")
        default: return nil
        }
    }

    static func title(_ action: String) -> String {
        once(action)?.title ?? settingTitle(action) ?? action
    }

    static func value(_ action: String, _ value: HelperJSON) -> String {
        if let flag = value.bool { return flag ? L10n.render("켜짐") : L10n.render("꺼짐") }
        switch action {
        case "mac.transportSelection":
            switch value.string {
            case "localOnly": return L10n.render("USB나 같은 Wi-Fi만")
            case "directOnly": return ProductTransportSelection.directOnly.title
            default: return L10n.render("자동, 안정 우선")
            }
        case "mac.mobileScreenTransport":
            return (MobileScreenTransport(rawValue: value.string ?? "") ?? .automatic).title
        case "mac.mobileScreenProfile":
            switch value.string {
            case "saver": return L10n.render("절약")
            case "balanced": return L10n.render("균형")
            case "responsive": return L10n.render("반응 우선")
            case "quality": return L10n.render("고화질")
            case "custom": return L10n.render("직접 설정")
            default: return L10n.render("자동")
            }
        case "mac.internetScreenQuality", "mac.localScreenQuality":
            guard let size = value["size"].int, let bitrate = value["bitrate"].int, let fps = value["fps"].int else {
                break
            }
            let codec = value["codec"].string == "h265" ? "H.265" : "H.264"
            return L10n.render("\(size)픽셀, \(bitrate)Mbps, \(fps)fps, \(codec)")
        case "mac.developerScreenMode":
            return value.string == "wirelessADB" ? L10n.render("무선 ADB 직결") : L10n.render("자동")
        case "mac.clipboardAuto":
            guard value["automatic"].bool == true else { return L10n.render("자동 동기화, 꺼짐") }
            switch (value["macToPhone"].bool == true, value["phoneToMac"].bool == true) {
            case (true, false): return L10n.render("자동 동기화, Mac → 폰")
            case (false, true): return L10n.render("자동 동기화, 폰 → Mac")
            default: return L10n.render("자동 동기화, 양방향")
            }
        case "mac.idleSleep":
            guard let minutes = value.int else { break }
            return minutes == 0 ? L10n.render("끄기") : L10n.render("\(minutes)분")
        case "phone.contentSync":
            guard value["automatic"].bool == true else { return L10n.render("꺼짐") }
            var parts = [L10n.render("자동으로 내려받고 업데이트")]
            if value["cellular"].bool == true { parts.append(L10n.render("폰 데이터 허용")) }
            if value["metered"].bool == true { parts.append(L10n.render("핫스팟과 데이터 제한 Wi-Fi 허용")) }
            return parts.joined(separator: ", ")
        default:
            break
        }
        return HelperEngineMapping.scalar(value)
    }

    static func proposalTitle(_ action: String, value: HelperJSON) -> String {
        if let once = once(action) { return once.title }
        let name = title(action)
        if let flag = value.bool { return flag ? L10n.render("\(name) 켜기") : L10n.render("\(name) 끄기") }
        return L10n.render("\(name): \(self.value(action, value))")
    }

    static func preview(_ action: String, current: HelperJSON, next: HelperJSON) -> HelperChangePreview {
        if let once = once(action) {
            return HelperChangePreview(
                question: once.question, current: "", next: "",
                impact: once.impact, actionTitle: once.button)
        }
        let name = title(action)
        let now = current == .null ? L10n.render("모름") : value(action, settingValue(action, bundle: current) ?? .null)
        if let flag = next.bool {
            return HelperChangePreview(
                question: flag
                    ? L10n.render("\(HelperWords.object(name)) 켤까요?") : L10n.render("\(HelperWords.object(name)) 끌까요?"),
                current: now, next: value(action, next), impact: impact(action, value: next),
                actionTitle: flag ? L10n.render("켜기") : L10n.render("끄기"))
        }
        return HelperChangePreview(
            question: L10n.render("\(HelperWords.object(name)) 바꿀까요?"), current: now, next: value(action, next),
            impact: impact(action, value: next), actionTitle: L10n.render("바꾸기"))
    }

    static func settingValue(_ action: String, bundle: HelperJSON) -> HelperJSON? {
        let values = bundle["values"] != .null ? bundle["values"] : bundle
        guard values.object != nil else { return nil }
        func field(_ key: String) -> HelperJSON? { values[key] == .null ? nil : values[key] }
        switch action {
        case "mac.transportSelection":
            guard let automatic = values["automaticTransport"].bool else { return nil }
            if automatic { return .string("automaticStable") }
            return .string(values["connectionMode"].string == "local" ? "localOnly" : "directOnly")
        case "mac.autoReconnect", "mac.developerScreenMode", "mac.idleSleep", "phone.mobileData",
            "phone.pauseNotificationsOnCellular":
            return field("value")
        case "mac.mobileScreenTransport": return field("transport")
        case "mac.mobileScreenProfile": return field("profile")
        case "mac.loginItem": return field("requestedEnabled")
        case "phone.usbDebugging": return field("usb")
        case "phone.wirelessDebugging": return field("wireless")
        case "phone.wirelessRestoreOnBoot": return field("consent")
        case "mac.internetScreenQuality", "mac.localScreenQuality":
            let keys = ["size", "bitrate", "fps", "codec"]
            guard keys.allSatisfy({ values[$0] != .null }) else { return nil }
            return .object(Dictionary(uniqueKeysWithValues: keys.map { ($0, values[$0]) }))
        case "mac.clipboardAuto", "phone.contentSync":
            return values
        default:
            return nil
        }
    }

    static func impact(_ action: String, value: HelperJSON) -> String {
        if let once = once(action) { return once.impact }
        let on = value.bool == true
        switch action {
        case "mac.transportSelection": return L10n.render("연결이 한 번 끊겼다가 다시 이어져요")
        case "mac.autoReconnect": return on ? L10n.render("연결이 끊기면 저절로 다시 이어요") : L10n.render("끊기면 직접 다시 연결해야 해요")
        case "mac.mobileScreenTransport", "mac.mobileScreenProfile", "mac.internetScreenQuality",
            "mac.localScreenQuality":
            return L10n.render("다음 화면 연결부터 적용돼요")
        case "mac.developerScreenMode": return L10n.render("화면 연결만 다시 시작돼요")
        case "mac.clipboardAuto": return L10n.render("복사한 글과 사진이 오가는 방향이 바뀌어요")
        case "mac.idleSleep": return L10n.render("조작이 없을 때 폰 화면을 다시 가리는 시간이 바뀌어요")
        case "mac.loginItem": return on ? L10n.render("Mac에 로그인하면 앱이 열려요") : L10n.render("로그인해도 앱이 열리지 않아요")
        case "phone.usbDebugging", "phone.wirelessDebugging":
            return on ? L10n.render("폰에서 허용 창이 뜰 수 있어요") : L10n.render("이 디버깅으로 쓰던 화면과 셸이 끊겨요")
        case "phone.wirelessRestoreOnBoot": return L10n.render("폰을 다시 켠 뒤의 동작만 바뀌어요")
        case "phone.mobileData":
            return on ? L10n.render("같은 Wi-Fi가 아니어도 연결을 유지해요") : L10n.render("USB나 같은 Wi-Fi에서만 연결돼요")
        case "phone.pauseNotificationsOnCellular":
            return on ? L10n.render("모바일 데이터일 때 알림 업데이트 안 함, Wi-Fi에서 자동 재개") : L10n.render("모바일 데이터에서도 알림이 와요")
        case "phone.contentSync": return L10n.render("목록과 미리보기를 미리 받는 때가 바뀌어요")
        default: return ""
        }
    }

    static func done(_ action: String, value: HelperJSON, automatic: Bool) -> String {
        if let once = once(action) { return automatic ? L10n.render("자동으로: \(once.done)") : once.done }
        let name = title(action)
        if let flag = value.bool {
            switch (flag, automatic) {
            case (true, false): return L10n.render("\(HelperWords.object(name)) 켰어요")
            case (false, false): return L10n.render("\(HelperWords.object(name)) 껐어요")
            case (true, true): return L10n.render("\(HelperWords.object(name)) 자동으로 켰어요")
            case (false, true): return L10n.render("\(HelperWords.object(name)) 자동으로 껐어요")
            }
        }
        let target = HelperWords.toward(self.value(action, value))
        return automatic
            ? L10n.render("\(HelperWords.object(name)) 자동으로 \(target) 바꿨어요")
            : L10n.render("\(HelperWords.object(name)) \(target) 바꿨어요")
    }

    static func notNow(_ action: String) -> String {
        switch action {
        case "mac.autoReconnect": return L10n.render("연결 방식이 자동일 때는 바꿀 수 없어요. 늘 저절로 다시 연결해요")
        case "mac.wakePhoneScreen": return L10n.render("폰 화면을 켜지 못했어요. 연결을 확인해 주세요")
        case "mac.refresh": return L10n.render("폰이 답하지 않아 연결 상태를 확인하지 못했어요")
        case "mac.recoverScreens", "mac.resetScreenPreparation": return L10n.render("열려 있는 폰 화면이 없어요")
        default: return L10n.render("지금은 적용할 수 없어요")
        }
    }

    static func outcome(_ action: String, value: HelperJSON, row: HelperJSON, automatic: Bool) -> (
        title: String, detail: String?
    )? {
        let verification = row["verification"].string ?? "notRequested"
        let completion = row["completion"].string ?? "confirmed"
        let checked = verification == "passed"
        let unchanged = row["state"].string == "noOp"
        if unchanged && completion == "confirmed" { return (L10n.render("이미 그렇게 되어 있어요"), nil) }
        if unchanged && !checked { return nil }
        if checked || completion == "confirmed" && (once(action) == nil || verification == "notRequested") {
            let observed = checked ? nil : settingValue(action, bundle: row["observedAfter"])
            return (
                done(action, value: observed ?? value, automatic: automatic), effect(action, value: observed ?? value)
            )
        }
        if once(action) == nil && completion == "partial" && verification == "notRequested" { return nil }
        let asked = L10n.render("\(HelperWords.object(proposalTitle(action, value: value))) 요청했어요")
        return (
            automatic ? L10n.render("자동으로: \(asked)") : asked,
            completion == "pendingExternal" ? L10n.render("시스템 설정에서 허용이 필요해요.") : once(action)?.impact
        )
    }

    static func effect(_ action: String, value: HelperJSON) -> String? {
        let text = impact(action, value: value)
        return text.isEmpty ? nil : text
    }

    static func change(_ action: String, before: HelperJSON, after: HelperJSON) -> String? {
        guard once(action) == nil else { return nil }
        guard let next = settingValue(action, bundle: after) ?? (after.bool.map(HelperJSON.bool)) else { return nil }
        if let previous = settingValue(action, bundle: before), previous != next {
            return L10n.render("\(value(action, previous)) → \(value(action, next))")
        }
        return HelperWords.toward(value(action, next))
    }
}
