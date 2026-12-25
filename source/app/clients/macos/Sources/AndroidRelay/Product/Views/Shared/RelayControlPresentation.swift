import AndroidRelayCore
import Foundation

enum RelayControlPresentation {
    static func title(_ item: MirrorToolbarItem) -> String {
        switch item {
        case .back: L10n.render("뒤로")
        case .home: L10n.render("홈")
        case .recents: L10n.render("최근 앱")
        case .rotate: L10n.render("화면 회전")
        case .rotationGuard: L10n.render("회전 가드")
        case .cover: L10n.render("폰 화면 가리기")
        case .more: L10n.render("더 보기")
        case .drawer: L10n.render("곁 서랍")
        case .wakeSleep: L10n.render("화면 켜기/끄기")
        case .volumeDown: L10n.render("볼륨 작게")
        case .volumeUp: L10n.render("볼륨 크게")
        case .volumeMute: L10n.render("음소거")
        case .audio: L10n.render("폰 소리를 Mac으로")
        }
    }

    static func symbol(_ item: MirrorToolbarItem) -> String {
        switch item {
        case .back: "chevron.backward"
        case .home: "house"
        case .recents: "square.on.square"
        case .rotate: "rotate.right"
        case .rotationGuard: "lock.rotation"
        case .cover: "lock.shield"
        case .more: "ellipsis"
        case .drawer: "sidebar.right"
        case .wakeSleep: "power"
        case .volumeDown: "speaker.minus"
        case .volumeUp: "speaker.plus"
        case .volumeMute: "speaker.slash"
        case .audio: "speaker.wave.2"
        }
    }

    static func title(_ command: RelayControlCommand) -> String {
        switch command {
        case .back: L10n.render("뒤로")
        case .forward: L10n.render("앞으로")
        case .home: L10n.render("홈")
        case .recents: L10n.render("최근 앱")
        case .screenWake: L10n.render("폰 화면 켜기")
        case .screenSleep: L10n.render("폰 잠자기(잠김)")
        case .volumeDown: L10n.render("볼륨 작게")
        case .volumeUp: L10n.render("볼륨 크게")
        case .volumeMute: L10n.render("음소거")
        case .rotate: L10n.render("화면 회전")
        case .rotationGuard: L10n.render("회전 가드")
        case .phoneAudioForwarding: L10n.render("폰 소리를 Mac으로")
        }
    }

    static func message(_ availability: RelayControlAvailability) -> String? {
        switch availability {
        case .available: nil
        case .offline: L10n.render("폰과 연결되어 있지 않아요")
        case .locked: L10n.render("폰이 잠겨 있어요")
        case .pending: L10n.render("처리 중이에요")
        case .permissionRequired: L10n.render("폰에서 권한이 필요해요")
        case .unsupported: L10n.render("이 폰에서는 지원하지 않아요")
        case .failed: L10n.render("처리하지 못했어요")
        }
    }

    static func message(_ feedback: RelayControlFeedback) -> String {
        let title = title(feedback.command)
        let timing = "\(feedback.milliseconds) ms"
        if let locked = feedback.rotationGuard, [.done, .pending].contains(feedback.outcome) {
            return (locked ? L10n.render("자동 회전을 껐어요") : L10n.render("자동 회전을 켰어요")) + ", " + timing
        }
        switch feedback.outcome {
        case .done: return title + ", " + L10n.render("완료") + ", " + timing
        case .pending: return title + ", " + L10n.render("요청됨") + ", " + timing
        case .blocked(let availability):
            return title + ", " + (message(availability) ?? L10n.render("처리하지 못했어요")) + ", " + timing
        }
    }

    static func title(_ action: MouseButtonAction) -> String {
        switch action {
        case .none: L10n.render("동작 없음")
        case .back: L10n.render("뒤로")
        case .home: L10n.render("홈")
        case .recents: L10n.render("최근 앱")
        case .volumeUp: L10n.render("볼륨 크게")
        case .volumeDown: L10n.render("볼륨 작게")
        case .volumeMute: L10n.render("음소거")
        case .wakePower: L10n.render("폰 화면 켜기")
        }
    }

    static func title(_ role: MouseSideRole) -> String {
        role == .back ? L10n.render("옆 버튼, 뒤로") : L10n.render("옆 버튼, 앞으로")
    }

    static func title(_ side: MirrorToolbarSide) -> String { side == .left ? L10n.render("왼쪽") : L10n.render("오른쪽") }

    static func title(_ destination: NotificationDestination) -> String {
        switch destination {
        case .phoneOnly: L10n.render("폰에서만")
        case .macOnly: L10n.render("Mac에서만")
        case .both: L10n.render("폰과 Mac 모두")
        case .macOnlyWhileConnected: L10n.render("연결된 동안 Mac에서만")
        }
    }

    static func message(_ outcome: BulkFeatureOutcome) -> String {
        switch outcome {
        case .enabled: L10n.render("켜짐")
        case .pending: L10n.render("대기 중")
        case .blocked(let reason): L10n.render("막힘") + ", " + reason
        case .permissionRequired(let reason): L10n.render("권한 필요") + ", " + reason
        }
    }
}
