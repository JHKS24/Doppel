import AndroidRelayCore
import Foundation

enum V4DeviceCard {
    static func rightAligned(_ buttons: [Action]) -> [Action] {
        buttons.filter { $0 == .disconnect } + buttons.filter { $0 != .disconnect }
    }

    enum PhoneStop: Equatable, Sendable {
        case paused(minutesLeft: Int?)
        case disconnected
        case held
        case off
    }

    enum State: Equatable, Sendable {
        case noDevice
        case connected
        case searching(ConnectionPhase, gap: PhoneGap? = nil)
        case pausedHere(minutesLeft: Int)
        case disconnected
        case phoneStopped(PhoneStop)
    }

    enum Action: Equatable, Sendable {
        case openScreen, disconnect, pause, reconnect, connect, retry, liftPhoneStop
    }

    static func state(
        paired: Bool, phase: ConnectionPhase, connected: Bool, gap: PhoneGap? = nil, pauseDeadline: Date?, now: Date,
        phoneStop: PhoneStop? = nil
    ) -> State {
        guard paired else { return .noDevice }
        if let phoneStop { return .phoneStopped(phoneStop) }
        if let deadline = pauseDeadline, deadline > now {
            return .pausedHere(minutesLeft: max(1, Int((deadline.timeIntervalSince(now) / 60).rounded(.up))))
        }
        if phase == .paused { return .pausedHere(minutesLeft: 1) }
        if connected { return .connected }
        switch phase {
        case .connected, .disconnected: return .disconnected
        case .searching, .connecting, .reconnecting, .paused: return .searching(phase, gap: gap)
        }
    }

    static func detail(_ state: State, route: MirrorLinkPath? = nil) -> String {
        switch state {
        case .noDevice: L10n.render("연결된 폰이 없어요")
        case .connected: route?.connectedSentence ?? L10n.render("연결됨")
        case .searching(let phase, let gap): gap?.line ?? phase.title
        case .pausedHere(let minutes): L10n.render("잠시 멈춤, \(minutes)분 남음")
        case .disconnected: L10n.render("연결을 끊었어요")
        case .phoneStopped(.paused(let minutes)):
            minutes.map { L10n.render("폰에서 잠시 멈춤, \($0)분 남음") } ?? L10n.render("폰에서 잠시 멈췄어요")
        case .phoneStopped(.disconnected): L10n.render("폰에서 연결을 끊었어요")
        case .phoneStopped(.held), .phoneStopped(.off): L10n.render("폰에서 연결을 멈췄어요")
        }
    }

    static func buttons(_ state: State, remoteResume: Bool = ConnectionControlsModel.phoneHoldLiftAvailable) -> [Action]
    {
        switch state {
        case .noDevice: [.connect]
        case .connected: [.disconnect]
        case .searching: [.retry]
        case .pausedHere: [.reconnect]
        case .disconnected: [.connect]
        case .phoneStopped(.off): []
        case .phoneStopped: remoteResume ? [.liftPhoneStop] : []
        }
    }

    static func offersPause(_ state: State) -> Bool { state == .connected }

    static func offersHelper(_ state: State) -> Bool {
        switch state {
        case .disconnected, .searching: true
        default: false
        }
    }

    static func offersDisconnectInMenu(_ state: State) -> Bool {
        if case .searching = state { return true }
        return false
    }

    static func hint(_ state: State, remoteResume: Bool = ConnectionControlsModel.phoneHoldLiftAvailable) -> String? {
        switch state {
        case .searching(_, let gap): gap?.advice
        case .phoneStopped: buttons(state, remoteResume: remoteResume).isEmpty ? PhoneHoldPresentation.hint : nil
        default: nil
        }
    }

    static func stopMessage(_ state: State, hasItems: Bool) -> String? {
        switch state {
        case .disconnected, .pausedHere, .phoneStopped:
            hasItems ? L10n.render("\(detail(state)). 마지막으로 받은 항목을 보여 줘요.") : detail(state)
        case .noDevice, .connected, .searching: nil
        }
    }

    static func homeLine(_ state: State, detail: String, hasItems: Bool, remoteResume: Bool) -> String {
        let line = stopMessage(state, hasItems: hasItems) ?? detail
        guard let hint = hint(state, remoteResume: remoteResume) else { return line }
        return line + (line.hasSuffix(".") ? " " : ". ") + hint
    }

    static func full(
        _ state: State, route: MirrorLinkPath? = nil,
        remoteResume: Bool = ConnectionControlsModel.phoneHoldLiftAvailable
    ) -> String {
        [detail(state, route: route), hint(state, remoteResume: remoteResume)].compactMap { $0 }.joined(separator: ". ")
    }

    static func refreshSchedule(_ state: State, phase: ConnectionPhase, pauseDeadline: Date?, now: Date) -> [Date] {
        guard case .pausedHere = state else { return [] }
        return ConnectionControlsModel.timelineDates(
            showsState: true, phase: phase, pausedUntil: pauseDeadline, now: now)
    }

    static func shared(_ action: Action) -> ConnectionControlsModel.Action? {
        switch action {
        case .openScreen: nil
        case .disconnect: .disconnect
        case .pause: .pause
        case .reconnect, .retry: .resume
        case .connect: .connect
        case .liftPhoneStop: .liftPhoneHold
        }
    }

    static func label(_ action: Action, paired: Bool = false) -> String {
        switch action {
        case .openScreen: L10n.render("폰 화면 열기")
        case .disconnect: L10n.render("연결 끊기")
        case .pause: L10n.render("1시간 멈춤")
        case .reconnect: PhoneConnectAction.reconnect.title
        case .retry: PhoneConnectAction.reconnecting.title
        case .liftPhoneStop: ConnectionControlsModel.title(.liftPhoneHold)
        case .connect: paired ? PhoneConnectAction.reconnect.title : L10n.render("연결하기")
        }
    }

    static func help(_ action: Action) -> String {
        action == .liftPhoneStop ? L10n.render("폰에서 멈춘 연결을 다시 이어요") : ""
    }

    enum Tone: Equatable { case on, stopped, off, trying }
    static func tone(_ state: State) -> Tone {
        switch state {
        case .connected: .on
        case .pausedHere, .phoneStopped: .stopped
        case .disconnected, .noDevice: .off
        case .searching: .trying
        }
    }
}

enum V4Sidebar {
    struct Group: Identifiable {
        let id: String
        let title: String?
        let sections: [ShellSection]
    }

    static var groups: [Group] {
        [
            Group(id: "home", title: nil, sections: [.home]),
            Group(id: "contact", title: L10n.render("연락"), sections: [.notifications, .messages, .calls]),
            Group(id: "phone", title: L10n.render("콘텐츠"), sections: [.photos, .files, .apps, .clipboard]),
        ]
    }

    static func title(_ section: ShellSection) -> String { section.title }
}

enum V4SettingsEntry: String, CaseIterable, Identifiable {
    case dashboard, general, appearance, helper, connection, notifications, messages, calls, screen, clipboard, files
    case permissions, storage, privacyHelp

    var id: String { rawValue }

    enum Group: String, CaseIterable { case app, phone, data }

    static let permissionItems: Set<String> = [
        "mac-permissions", "permission-inbox", "phone-permission-request",
        "mac-screen-sharing", "mac-find", "mac-media-control", "mac-notifications", "v4-permissions",
    ]
    static let appearanceItem = "v4-appearance"
    static let messagesItem = "v4-messages"
    static let helperItem = "v4-helper"

    var relatedPages: [Self] {
        switch self {
        case .messages, .calls: [.messages, .calls]
        case .clipboard, .files: [.clipboard, .files]
        default: [self]
        }
    }
    var sidebarTitle: String { sidebarTitle(language: L10n.language) }

    func sidebarTitle(language: AppLanguage) -> String {
        switch self {
        case .messages, .calls: L10n.render("연락", language: language)
        case .clipboard, .files: L10n.render("공유", language: language)
        default: title(language: language)
        }
    }

    var group: Group? {
        switch self {
        case .dashboard: nil
        case .general, .appearance, .helper: .app
        case .connection, .notifications, .messages, .calls, .screen, .clipboard, .files: .phone
        case .permissions, .storage, .privacyHelp: .data
        }
    }

    static func rows(_ group: Group) -> [Self] { allCases.filter { $0.group == group && $0.relatedPages.first == $0 } }

    static func title(_ group: Group) -> String {
        switch group {
        case .app: L10n.render("앱")
        case .phone: L10n.render("폰 연동")
        case .data: L10n.render("데이터 및 개인정보")
        }
    }

    var title: String { title(language: L10n.language) }

    func title(language: AppLanguage) -> String {
        switch self {
        case .dashboard: L10n.render("설정 홈", language: language)
        case .permissions: L10n.render("권한 및 제어", language: language)
        case .connection: L10n.render("기기와 연결", language: language)
        case .notifications: L10n.render("알림", language: language)
        case .messages: L10n.render("문자", language: language)
        case .calls: L10n.render("전화", language: language)
        case .screen: L10n.render("화면", language: language)
        case .clipboard: L10n.render("클립보드", language: language)
        case .files: L10n.render("사진과 파일", language: language)
        case .appearance: L10n.render("모양", language: language)
        case .general: L10n.render("일반", language: language)
        case .storage: L10n.render("저장 공간과 성능", language: language)
        case .helper: "Dopp"
        case .privacyHelp: L10n.render("개인정보와 문제 해결", language: language)
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: "house"
        case .permissions: "lock"
        case .connection: "link"
        case .notifications: "bell"
        case .messages: "bubble.left"
        case .calls: "phone"
        case .screen: "iphone"
        case .clipboard: "doc.on.clipboard"
        case .files: "photo.on.rectangle"
        case .appearance: "paintpalette"
        case .general: "gearshape"
        case .storage: "shippingbox"
        case .helper: "sparkle"
        case .privacyHelp: "shield"
        }
    }

    var subtitle: String {
        switch self {
        case .dashboard: L10n.render("연결 상태, 기능 및 권한")
        case .permissions: L10n.render("폰에서 Mac 찾기, 미디어 제어 및 권한 요청")
        case .connection: L10n.render("저장한 폰과 연결 방식")
        case .notifications: L10n.render("폰 알림을 Mac에서 보고 정리해요")
        case .messages: L10n.render("받은 문자를 Mac에서 보고 보내요")
        case .calls: L10n.render("전화를 Mac에서 받고 걸어요")
        case .screen: L10n.render("폰 화면을 Mac 창에서 보고 조작해요")
        case .clipboard: L10n.render("복사한 내용을 Mac과 폰이 나눠요")
        case .files: L10n.render("사진과 파일을 주고받아요")
        case .appearance: L10n.render("화면 모드, 강조 색, 미디어 카드")
        case .general: L10n.render("언어, 시작, 앱 정보와 업데이트, 안내, 개발자 모드")
        case .storage: L10n.render("캐시와 캐시 폴더, 앱 부하와 그 기록, 앱 데이터")
        case .helper: L10n.render("AI 연결과 모델, 한도, 변경 기록")
        case .privacyHelp: L10n.render("개인정보 설명, 지연 측정, 진단")
        }
    }

    var features: [ProductFeature] {
        switch self {
        case .notifications: [.notifications]
        case .messages: [.messages]
        case .calls: [.calls]
        case .screen: [.screen]
        case .clipboard: [.clipboard]
        case .files: [.photos, .files]
        default: []
        }
    }

    var location: SettingsLocation {
        switch self {
        case .dashboard: SettingsLocation(page: .features)
        case .permissions: SettingsLocation(page: .features, itemID: "v4-permissions")
        case .connection: SettingsLocation(page: .connection)
        case .notifications: SettingsLocation(page: .notifications)
        case .messages: SettingsLocation(page: .calls, itemID: Self.messagesItem)
        case .calls: SettingsLocation(page: .calls)
        case .screen: SettingsLocation(page: .screen)
        case .clipboard: SettingsLocation(page: .clipboard)
        case .files: SettingsLocation(page: .files)
        case .appearance: SettingsLocation(page: .general, itemID: Self.appearanceItem)
        case .general: SettingsLocation(page: .general)
        case .storage: SettingsLocation(page: .storage)
        case .helper: SettingsLocation(page: .privacyHelp, itemID: Self.helperItem)
        case .privacyHelp: SettingsLocation(page: .privacyHelp)
        }
    }

    static func selected(_ location: SettingsLocation, preferAppearance: Bool) -> Self {
        if let id = location.itemID, permissionItems.contains(id) { return .permissions }
        switch location.page {
        case .general:
            let appearanceItems: Set<String> = [appearanceItem, "accent", "appearance", "media-card"]
            return preferAppearance || appearanceItems.contains(location.itemID ?? "") ? .appearance : .general
        case .calls: return location.itemID == messagesItem || location.itemID == "message-preview" ? .messages : .calls
        case .privacyHelp:
            return location.itemID == helperItem || location.itemID?.hasPrefix("helper-") == true
                ? .helper : .privacyHelp
        case .features: return .dashboard
        default: return allCases.first { $0.location.page == location.page } ?? .connection
        }
    }

    static func featureTarget(_ feature: ProductFeature) -> String {
        feature == .messages ? messagesItem : "v4-feature-" + feature.rawValue
    }

    static func showsSetting(_ id: String, developer: Bool, viewOnlyProjection: Bool) -> Bool {
        switch id {
        case "screen-capture-route": developer || viewOnlyProjection
        case "mac-away", "screen-recovery": developer
        default: true
        }
    }
    static let featureListTarget = "v4-features"

    static func featureLocation(_ feature: ProductFeature) -> SettingsLocation {
        let entry = allCases.first { $0.features.contains(feature) }!
        return SettingsLocation(page: entry.location.page, itemID: featureTarget(feature))
    }

    static func searchLocation(_ item: SettingsSearchItem) -> SettingsLocation {
        searchLocation(item, profile: .custom, style: .toolbar)
    }

    static func searchLocation(
        _ item: SettingsSearchItem, profile: MobileScreenProfile, style: MirrorChromeStyle,
        opensProtectionSettings: @autoclosure () -> Bool = true
    ) -> SettingsLocation {
        if item.id == "screen-protection-status", !opensProtectionSettings() {
            return .init(page: .screen, itemID: "screen-cover")
        }
        if profile != .custom,
            ["internet-size", "internet-bitrate", "internet-fps", "internet-codec"].contains(item.id)
        {
            return .init(page: .screen, itemID: "internet-profile")
        }
        if (item.id == "mirror-toolbar" && (style == .v4 || style == .deviceFrame))
            || (item.id == "mirror-v4-title" && style != .v4)
        {
            return .init(page: .screen, itemID: "mirror-chrome")
        }
        if item.id == "clipboard-feature" { return featureLocation(.clipboard) }
        if item.id == "file-features" { return featureLocation(.files) }
        if item.id.hasPrefix("feature-"),
            let feature = ProductFeature(rawValue: String(item.id.dropFirst("feature-".count)))
        {
            return featureLocation(feature)
        }
        if item.id == "features" { return SettingsLocation(page: .features, itemID: featureListTarget) }
        if permissionItems.contains(item.id) { return SettingsLocation(page: .features, itemID: item.id) }
        return item.location
    }

    static func searchTitle(_ item: SettingsSearchItem) -> String {
        selected(searchLocation(item), preferAppearance: false).title
    }

    static func searchPageNames(_ item: SettingsSearchItem) -> [String] {
        let entry = selected(searchLocation(item), preferAppearance: false)
        return AppLanguage.allCases.flatMap { language in
            let page = entry.title(language: language)
            let group = entry.sidebarTitle(language: language)
            return page == group ? [page] : [page, group]
        }
    }

    enum Dot: Equatable { case on, off, partial }

    static func dot(enabled: [Bool]) -> Dot? {
        guard !enabled.isEmpty else { return nil }
        if enabled.allSatisfy({ $0 }) { return .on }
        return enabled.contains(true) ? .partial : .off
    }
}

enum V4FeatureLine {
    enum Phone: Equatable { case allowed, off, unknown }

    static func phone(connected: Bool, policy: [String: Bool]?, feature: ProductFeature) -> Phone {
        guard connected, let value = policy?[feature.rawValue] else { return .unknown }
        return value ? .allowed : .off
    }

    static func text(mac: Bool, phone: Phone) -> String {
        let macPart = mac ? L10n.render("Mac 켜짐") : L10n.render("Mac 꺼짐")
        let phonePart =
            switch phone {
            case .allowed: L10n.render("폰 허용됨")
            case .off: L10n.render("폰 꺼짐")
            case .unknown: L10n.render("폰 확인 전")
            }
        return macPart + ", " + phonePart
    }

    static func works(mac: Bool, phone: Phone) -> Bool { mac && phone == .allowed }

    static func summary(_ lines: [(mac: Bool, phone: Phone)]) -> String {
        let works = lines.map { Self.works(mac: $0.mac, phone: $0.phone) }
        if !works.isEmpty, works.allSatisfy({ $0 }) { return L10n.render("켜짐") }
        if lines.allSatisfy({ !$0.mac }) { return L10n.render("꺼짐") }
        if works.contains(true) { return L10n.render("일부 켜짐") }
        return lines.contains { $0.mac && $0.phone == .unknown } ? L10n.render("폰 확인 전") : L10n.render("폰 꺼짐")
    }

    static func status(mac: RelayFeatureState, phone: RelayFeatureState, phoneName: String?) -> String {
        let name = (phoneName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return L10n.render("Mac: \(mac.title), \(name.isEmpty ? L10n.render("폰") : name): \(phone.title)")
    }

    static func labels(
        _ setup: ProductFeatureSetupState, feature: ProductFeature, mac: Bool, status: ProductStatus?,
        macNotificationsReady: Bool?, clipboard: ClipboardDetection? = nil
    ) -> (mac: RelayFeatureState, phone: RelayFeatureState) {
        let macLabel: RelayFeatureState =
            !mac
            ? .off
            : feature != .notifications
                ? .on
                : macNotificationsReady.map { $0 ? .on : .needed } ?? .unchecked
        let phoneLabel: RelayFeatureState =
            switch phone(connected: status?.connected == true, policy: status?.policy, feature: feature) {
            case .off: .off
            case .unknown: .unchecked
            case .allowed where feature == .clipboard && status?.isPrimaryMac == false: .primaryMac
            case .allowed where feature == .clipboard && mac && clipboard != nil: clipboard?.phoneLabel ?? .unchecked
            case .allowed:
                setup == .ready
                    ? .allowed : status?.accessGranted(feature).map { $0 ? .allowed : .needed } ?? .unchecked
            }
        return (macLabel, phoneLabel)
    }

    static func merged(_ states: [RelayFeatureState]) -> RelayFeatureState {
        if states.contains(.needed) { return .needed }
        if states.contains(.unchecked) { return .unchecked }
        guard let first = states.first else { return .unchecked }
        return states.allSatisfy { $0 == first } ? first : .partial
    }
}

enum V4FeatureState: Equatable {
    case on, partial, check, off

    static func of(_ states: [ProductFeatureSetupState]) -> Self? {
        guard !states.isEmpty else { return nil }
        let used = states.filter { $0 != .macDisabled && $0 != .phoneDisabled }
        if used.isEmpty { return .off }
        if used.contains(where: { $0 == .macPermissionRequired || $0 == .phonePermissionRequired }) { return .check }
        if used.contains(where: { $0 == .disconnected || $0 == .pending }) { return nil }
        return used.count == states.count ? .on : .partial
    }

    var title: String {
        switch self {
        case .on: L10n.render("켜짐")
        case .partial: L10n.render("일부 켜짐")
        case .check: L10n.render("허용 필요")
        case .off: L10n.render("꺼짐")
        }
    }
}
