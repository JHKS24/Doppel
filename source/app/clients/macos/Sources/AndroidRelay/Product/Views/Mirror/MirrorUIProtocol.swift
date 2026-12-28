import AndroidRelayCore
import Foundation

enum MirrorUIAction: String, Codable, CaseIterable, Sendable {
    case cover, wake, retry, drawer, ready, recovering, coverUndo, screenOff, hidden, shown, raised, frameReady
    case lit, darkened, blacked
}

struct MirrorDrawerFit: Codable, Equatable, Sendable {
    let windowNumber: Int
    let width: Double
    let left: Bool
}

struct MirrorWindowFrame: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    var windowNumber: Int? = nil
    var visible: Bool? = nil
    var level: Int? = nil
    var isValid: Bool {
        [x, y, width, height].allSatisfy(\.isFinite)
            && width >= 100 && height >= 100 && width <= 20_000 && height <= 20_000
            && abs(x) <= 100_000 && abs(y) <= 100_000
            && windowNumber.map { $0 > 0 && $0 <= Int(UInt32.max) } != false
            && level.map { $0 == 0 || $0 == 3 } != false
    }
}

struct MirrorSensitivity: Codable, Equatable, Sendable {
    let trackpad: Double
    let wheel: Double
    var isValid: Bool {
        trackpad.isFinite && wheel.isFinite
            && ScrcpyOptions.trackpadSensitivityRange.contains(trackpad)
            && ScrcpyOptions.scrollSensitivityRange.contains(wheel)
    }
}

enum MirrorUIEvent: Equatable, Sendable {
    case action(MirrorUIAction)
    case frame(MirrorWindowFrame)
    case fileDrop(URL)
    case screenshotSaved(Bool)
    case sensitivity(MirrorSensitivity)
    case toolbarLayout(MirrorToolbarLayout)
    case command(RelayControlCommand)
    case link(MirrorLinkAction)
    case quality(Int)
    case qualityStep(MirrorQualityMenu.Step)
}

struct MirrorQualityMenu: Codable, Equatable, Sendable {
    static let choices = [2, 4, 8, 12, 16, 20]
    enum Step: String, Sendable {
        case lower, raise
        func next(from current: Int) -> Int? {
            switch self {
            case .lower: MirrorQualityMenu.choices.last { $0 < current }
            case .raise: MirrorQualityMenu.choices.first { $0 > current }
            }
        }
    }
    let current: Int
    var choices = Self.choices
    let enabled: Bool
    var status: String?

    static func live(_ cap: MirrorLiveBitrateCap, quality: MirrorStreamQuality?) -> Self {
        let status =
            quality?.appliedBitrateCap == cap
            ? nil
            : quality?.adaptationFailure == nil
                ? L10n.render("적용 중") : L10n.render("적용됐는지 확인하지 못했어요")
        return Self(current: cap.megabits, enabled: true, status: status)
    }
}

struct MirrorUIReceiptParser {
    static let prefix = "ANDROID_RELAY_UI_V1 "
    private var line = Data()
    private var overflow = false
    private(set) var pendingScreenshots = 0
    mutating func append(_ data: Data) -> [MirrorUIEvent] {
        var events: [MirrorUIEvent] = []
        for byte in data {
            if byte == 10 {
                defer {
                    line.removeAll(keepingCapacity: true)
                    overflow = false
                }
                guard !overflow, let text = String(data: line, encoding: .utf8), text.hasPrefix(Self.prefix) else {
                    continue
                }
                let value = String(text.dropFirst(Self.prefix.count))
                if let action = MirrorUIAction(rawValue: value) {
                    events.append(.action(action))
                } else if value == "screenshotSaving" {
                    pendingScreenshots += 1
                } else if pendingScreenshots > 0, value == "screenshotSaved" || value == "screenshotFailed" {
                    pendingScreenshots -= 1
                    events.append(.screenshotSaved(value == "screenshotSaved"))
                } else if value.hasPrefix("drop "), let bytes = Data(base64Encoded: String(value.dropFirst(5))),
                    bytes.first == 47, !bytes.contains(0), let path = String(data: bytes, encoding: .utf8)
                {
                    events.append(.fileDrop(URL(fileURLWithPath: path, isDirectory: false)))
                } else if value.hasPrefix("sensitivity "), let bytes = Data(base64Encoded: String(value.dropFirst(12))),
                    let sensitivity = try? JSONDecoder().decode(MirrorSensitivity.self, from: bytes),
                    sensitivity.isValid
                {
                    events.append(.sensitivity(sensitivity))
                } else if value.hasPrefix("toolbar "),
                    let layout = MirrorToolbarLayout(wire: String(value.dropFirst(8)))
                {
                    events.append(.toolbarLayout(layout))
                } else if value.hasPrefix("command "),
                    let command = RelayControlCommand(rawValue: String(value.dropFirst(8)))
                {
                    events.append(.command(command))
                } else if value.hasPrefix("link "), let action = MirrorLinkAction(rawValue: String(value.dropFirst(5)))
                {
                    events.append(.link(action))
                } else if value.hasPrefix("quality ") {
                    let choice = value.dropFirst(8)
                    if let step = MirrorQualityMenu.Step(rawValue: String(choice)) {
                        events.append(.qualityStep(step))
                    } else if let megabits = Int(choice), MirrorQualityMenu.choices.contains(megabits) {
                        events.append(.quality(megabits))
                    }
                } else if value.hasPrefix("frame "), let bytes = Data(base64Encoded: String(value.dropFirst(6))),
                    let frame = try? JSONDecoder().decode(MirrorWindowFrame.self, from: bytes), frame.isValid
                {
                    events.append(.frame(frame))
                }
            } else if !overflow {
                if line.count < 2_048 {
                    line.append(byte)
                } else {
                    overflow = true
                    line.removeAll(keepingCapacity: true)
                }
            }
        }
        return events
    }
}

enum MirrorPresentationState: String, Codable, Sendable {
    case connecting, awaitingFrame, live, stalled, screenOff, reconnecting

    static func resolve(state: MirroringState, recovering: Bool) -> Self {
        if case .screenOff = state { return .screenOff }
        if case .problem = state { return .stalled }
        if recovering { return .reconnecting }
        switch state {
        case .idle, .preparing, .stopping: return .connecting
        case .awaitingFrame: return .awaitingFrame
        case .running: return .live
        case .screenOff: return .screenOff
        case .problem: return .stalled
        }
    }
    var title: String { MirrorStateCopy.title(self) }
}

struct MirrorUIPayload: Codable, Equatable, Sendable {
    let version: Int
    let title: String
    let state: String
    let covering: Bool
    let canCover: Bool
    let canUndo: Bool
    let detail: String
    let labels: [String: String]
    var drawerFit: MirrorDrawerFit? = nil
    var holdLastFrame = false
    var waitForFrame = false
    var wakes = 0
    var notice = ""
    var coverProblem = ""
    var canControl = true
    var trackpadSensitivity = ScrcpyOptions.defaultTrackpadSensitivity
    var wheelSensitivity = ScrcpyOptions.defaultScrollSensitivity
    var receivedFPSFromHost = false
    var receivedFPS: Double? = nil
    var receivedFPSObservedAt: Double? = nil
    var controls = MirrorControlsPresentation()
    var link: MirrorLinkPresentation? = nil
    var quality: MirrorQualityMenu? = nil

    static func make(
        name: String?, model: String?, presentation: MirrorPresentationState,
        covering: Bool, canCover: Bool, canUndo: Bool, detail: String,
        status: MirrorEngineStatus = MirrorEngineStatus()
    ) -> Self {
        let copy = [
            "back": L10n.render("뒤로"), "home": L10n.render("홈"), "recents": L10n.render("최근 앱"),
            "rotate": L10n.render("폰 화면 돌리기"),
            "rotationGuard": L10n.render("회전 가드"),
            "toolbarCustomize": L10n.render("툴바 설정"), "toolbarPosition": L10n.render("표시 위치"),
            "toolbarTop": L10n.render("상단 표시"), "toolbarBottom": L10n.render("하단 표시"),
            "toolbarOrder": L10n.render("버튼 순서, 왼쪽부터"), "toolbarEarlier": L10n.render("앞으로 이동"),
            "toolbarLater": L10n.render("뒤로 이동"), "toolbarReset": L10n.render("기본값 복원"), "done": L10n.render("완료"),
            "cover": L10n.render("폰 화면 가리기"), "uncover": L10n.render("가리기 해제"), "more": L10n.render("더 보기"),
            "drawer": L10n.render("곁 서랍"),
            "volumeUp": L10n.render("볼륨 크게"), "volumeDown": L10n.render("볼륨 작게"),
            "notifications": L10n.render("알림창 내리기"),
            "screenshotName": L10n.render("스크린샷"),
            "screenshot": L10n.render("스크린샷을 Mac에 저장"), "screenOff": L10n.render("폰 잠자기(잠김)"),
            "panelOff": L10n.render("폰 화면만 끄기(미러 유지)"),
            "panelOn": L10n.render("폰 화면 다시 켜기"), "actualSize": L10n.render("실제 크기"),
            "alwaysOnTop": L10n.render("항상 위에 표시"), "wake": L10n.render("폰 화면 켜기"),
            "wakeConnecting": L10n.render("폰 깨우기"),
            "retry": L10n.render("다시 연결"), "retryNow": L10n.render("지금 다시 연결"), "undo": L10n.render("다시 가리기"),
            "deviceStep": L10n.render("폰과 연결됨"), "videoStep": L10n.render("영상 통로 준비됨"),
            "stalled": L10n.render("폰 화면을 받지 못했어요"),
            "offTitle": L10n.render("폰 화면이 꺼져 있어요"), "deviceMenu": L10n.render("기기"),
            "screenshotSaved": L10n.render("스크린샷을 Mac에 저장했어요"), "screenshotFailed": L10n.render("스크린샷을 저장하지 못했어요"),
            "copyImage": L10n.render("화면을 이미지로 복사"), "copyImageDone": L10n.render("화면을 이미지로 복사했어요"),
            "pauseHint": L10n.render("일시 정지했어요. ⌥⇧Z를 눌러 다시 재생해 주세요."),
            "pasteTooLong": L10n.render("글이 너무 길어 붙여넣지 못했어요."),
            "copyImageFailed": L10n.render("복사하지 못했어요. 다시 시도해 주세요."),
            "trackpadSensitivity": L10n.render("트랙패드 스크롤 감도"),
            "wheelSensitivity": L10n.render("휠 스크롤 감도"), "sensitivityReset": L10n.render("스크롤 감도 기본값 복원"),
            "frameRate": L10n.render("프레임 표시"),
            "quality": L10n.render("화질"), "qualityLower": L10n.render("화질 낮추기"),
            "qualityRaise": L10n.render("화질 높이기"), "qualityCap": L10n.render("데이터 상한"),
            "wakeSleep": L10n.render("화면 켜기/끄기"), "volumeMute": L10n.render("음소거"),
            "audio": L10n.render("폰 소리를 Mac으로"), "toolbarAdd": L10n.render("추가"), "toolbarRemove": L10n.render("제거"),
            "toolbarLeft": L10n.render("왼쪽"), "toolbarRight": L10n.render("오른쪽"), "toolbarHidden": L10n.render("숨긴 버튼"),
            "toolbarSide": L10n.render("위치"), "toolbarNone": L10n.render("숨긴 버튼 없음"),
            "commandUnsupported": L10n.render("이 폰에서는 지원하지 않아요"), "commandOffline": L10n.render("폰과 연결되어 있지 않아요"),
            "commandLocked": L10n.render("폰이 잠겨 있어요"), "commandPending": L10n.render("처리 중이에요"),
            "commandPermission": L10n.render("폰에서 권한이 필요해요"), "commandFailed": L10n.render("처리하지 못했어요"),
            "frameRateReceived": L10n.render("영상 수신"), "frameRatePresented": L10n.render("영상 표시"),
        ].merging(MirrorChromePresentation.v4EngineLabels) { first, _ in first }
            .merging(RecordedUnlockPresentation.windowLabels) { first, _ in first }
        var labels = copy
        labels["coverStatus"] =
            covering
            ? L10n.render("폰 화면을 가리고 있어요. 가리기 해제")
            : status.protectionNeedsUpdate
                ? ScreenProtectionStatusPresentation.updateTitle
                : status.protectionOpeningFailed
                    ? ScreenProtectionStatusPresentation.openingFailedTitle
                    : status.protectionProgress.title ?? L10n.render("폰 화면 가리기")
        labels["stateTitle"] = MirrorStateCopy.title(
            presentation, freshFrame: status.freshFrame,
            geometryChanged: status.geometryChanged)
        labels["reconnecting"] = MirrorStateCopy.reconnecting(geometryChanged: status.geometryChanged)
        labels["frameStep"] = MirrorStateCopy.frameStep(freshFrame: status.freshFrame)
        labels["waitingDetail"] = MirrorStateCopy.waitingDetail(unencryptedVideo: status.unencryptedVideo)
        labels["wakeDetail"] = covering || status.wakeReleasesProtection ? L10n.render("가리기도 풀려요") : ""
        let cover =
            (presentation == .reconnecting ? canCover && covering : canCover)
            && (covering || !status.protectionNeedsUpdate)
        var payload = Self(
            version: 1, title: MirrorWindowTitle.make(name: name, model: model, covering: covering),
            state: presentation.rawValue, covering: covering, canCover: cover, canUndo: canUndo,
            detail: detail, labels: labels)
        payload.notice = status.liveNotice(presentation)
        if status.protectionOpeningFailed {
            payload.coverProblem = ScreenProtectionStatusPresentation.openingFailedTitle
        }
        return payload
    }
    var encoded: String? {
        guard let bytes = try? JSONEncoder().encode(self), bytes.count <= 24_000 else { return nil }
        return bytes.base64EncodedString()
    }
}

struct MirrorRecoveryAttention {
    private(set) var recovering = false
    mutating func begin() -> Bool {
        guard !recovering else { return false }
        recovering = true
        return true
    }
    mutating func finish() { recovering = false }
}
