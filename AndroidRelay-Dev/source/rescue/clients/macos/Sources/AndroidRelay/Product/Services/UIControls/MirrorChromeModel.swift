import AndroidRelayCore
import Foundation

@MainActor final class MirrorChromeModel: ObservableObject {
    @Published private(set) var settings: MirrorChromeSettings
    @Published private(set) var resetRevision = 0
    private let store: MirrorChromeStore
    var announce: () -> Void = {
        DistributedNotificationCenter.default().postNotificationName(
            MirrorChromeStore.changedNotification, object: nil, userInfo: nil, deliverImmediately: true)
    }

    private var observer: NSObjectProtocol?

    init(store: MirrorChromeStore, center: NotificationCenter = DistributedNotificationCenter.default()) {
        self.store = store
        settings = store.load()
        observer = center.addObserver(forName: MirrorChromeStore.changedNotification, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    func reload() {
        let stored = store.load()
        if stored != settings { settings = stored }
    }

    private func edit(_ change: (inout MirrorChromeSettings) -> Void) {
        let latest = store.load()
        var next = latest
        change(&next)
        if next != latest {
            store.save(next)
            announce()
        }
        if settings != next { settings = next }
    }

    func setStyle(_ value: MirrorChromeStyle) { edit { $0.style = value } }
    func setPlacement(_ value: MirrorToolbarPlacement) { edit { $0.placement = value } }
    func setSeparateLandscape(_ separate: Bool) {
        edit { $0.landscapePlacement = separate ? ($0.landscapePlacement ?? $0.placement) : nil }
    }
    func setLandscapePlacement(_ value: MirrorToolbarPlacement) { edit { $0.landscapePlacement = value } }
    func setEdgeAutoHide(_ value: Bool) { edit { $0.edgeBar.autoHide = value } }
    func setEdgeDelay(_ value: Double) {
        edit { $0.edgeBar = MirrorEdgeBarSettings(autoHide: $0.edgeBar.autoHide, delay: value, edge: $0.edgeBar.edge) }
    }
    func setEdge(_ value: MirrorEdgeBarEdge) { edit { $0.edgeBar.edge = value } }
    func setNavigation(_ value: MirrorDeviceNavigation) { edit { $0.deviceFrame.navigation = value } }
    func setSideButtons(_ value: Bool) { edit { $0.deviceFrame.sideButtons = value } }
    func setCamera(_ value: MirrorCameraHole) { edit { $0.deviceFrame.camera = value } }
    func setBezel(_ value: MirrorBezelColor) { edit { $0.deviceFrame.bezel = value } }
    func setDrawerSide(_ value: MirrorDrawerSide) { edit { $0.drawerSide = value } }
    func setV4Shown(_ bar: MirrorV4Look.Bar, _ item: String, _ value: Bool) {
        edit { $0.v4.setShown(bar, item, value) }
    }
    func setV4Mode(_ bar: MirrorV4Look.Bar, _ item: String, _ value: MirrorV4Look.Mode) {
        edit { $0.v4.setMode(bar, item, value) }
    }
    func moveV4(_ bar: MirrorV4Look.Bar, _ item: String, by step: Int) { edit { $0.v4.move(bar, item, by: step) } }
    func setV4TopWidth(_ value: MirrorV4Look.Width) { edit { $0.v4.top = value } }
    func setV4BottomWidth(_ value: MirrorV4Look.Width) { edit { $0.v4.bottom = value } }
    func setV4Hint(_ value: Bool) { edit { $0.v4.hint = value } }
    func setV4Label(_ bar: MirrorV4Look.Bar, _ item: String, _ text: String) {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        edit { $0.v4Labels[MirrorV4Look.labelKey(bar, item)] = name.isEmpty ? nil : name }
    }
    func resetV4() {
        edit {
            $0.v4 = MirrorV4Look()
            $0.v4Labels = [:]
        }
        resetRevision += 1
    }

    func reset() {
        store.reset()
        settings = store.load()
        resetRevision += 1
        announce()
    }
}

enum MirrorChromePresentation {
    static func title(_ style: MirrorChromeStyle) -> String {
        switch style {
        case .toolbar: L10n.render("도구 막대")
        case .edge: L10n.render("가장자리 막대")
        case .deviceFrame: L10n.render("폰 모양")
        case .v4: L10n.render("기본")
        }
    }
    static func detail(_ style: MirrorChromeStyle) -> String {
        switch style {
        case .toolbar: L10n.render("버튼 줄을 창의 위, 아래, 옆에 두거나 영상 위에 띄워요.")
        case .edge: L10n.render("평소에는 버튼이 없어요. 가장자리에 마우스를 두면 작은 막대가 열리고, 창에서 Command K로 모든 명령을 찾아요.")
        case .deviceFrame: L10n.render("진짜 폰처럼 테두리, 옆면 버튼, 아래쪽 내비게이션 버튼을 그려요.")
        case .v4: L10n.render("창 도구는 위 막대에, 뒤로, 홈, 최근 앱은 폰처럼 영상 아래에 둬요.")
        }
    }
    static func title(_ placement: MirrorToolbarPlacement) -> String {
        switch placement {
        case .top: L10n.render("위")
        case .bottom: L10n.render("아래")
        case .left: L10n.render("왼쪽")
        case .right: L10n.render("오른쪽")
        case .float: L10n.render("떠 있는 막대")
        }
    }
    static func title(_ edge: MirrorEdgeBarEdge) -> String {
        switch edge {
        case .top: L10n.render("위")
        case .bottom: L10n.render("아래")
        case .left: L10n.render("왼쪽")
        case .right: L10n.render("오른쪽")
        }
    }
    static func title(_ navigation: MirrorDeviceNavigation) -> String {
        navigation == .threeButton ? L10n.render("버튼 3개") : L10n.render("제스처 줄")
    }
    static func title(_ camera: MirrorCameraHole) -> String {
        switch camera {
        case .auto: L10n.render("자동")
        case .top: L10n.render("위쪽 가운데")
        case .left: L10n.render("위쪽 왼쪽")
        case .none: L10n.render("없음")
        }
    }
    static func title(_ color: MirrorBezelColor) -> String {
        switch color {
        case .auto: L10n.render("자동")
        case .black: L10n.render("검정")
        case .silver: L10n.render("은색")
        }
    }
    static func title(_ side: MirrorDrawerSide) -> String {
        switch side {
        case .auto: L10n.render("자동")
        case .left: L10n.render("왼쪽")
        case .right: L10n.render("오른쪽")
        }
    }
    static func groupTitle(_ side: MirrorToolbarSide, placement: MirrorToolbarPlacement) -> String {
        if placement.isVertical { return side == .left ? L10n.render("위쪽") : L10n.render("아래쪽") }
        return side == .left ? L10n.render("왼쪽") : L10n.render("오른쪽")
    }
    static func v4Title(_ bar: MirrorV4Look.Bar, _ item: String) -> String {
        switch (bar, item) {
        case (.title, "name"): L10n.render("이름")
        case (.title, "link"): L10n.render("연결 표시")
        case (.title, "fps"): "FPS"
        case (.tools, "cover"): L10n.render("가리기")
        case (.tools, "rotate"): L10n.render("회전")
        case (.tools, "shot"): L10n.render("스크린샷")
        case (.tools, "drawer"): L10n.render("곁 서랍")
        case (.tools, "more"): L10n.render("더 보기")
        case (.nav, "back"): L10n.render("뒤로")
        case (.nav, "home"): L10n.render("홈")
        case (.nav, "recents"): L10n.render("최근 앱")
        default: item
        }
    }
    static func title(_ bar: MirrorV4Look.Bar) -> String {
        switch bar {
        case .title: L10n.render("제목 막대")
        case .tools: L10n.render("위 도구")
        case .nav: L10n.render("아래 폰 버튼")
        }
    }
    static func title(_ mode: MirrorV4Look.Mode) -> String {
        switch mode {
        case .icon: L10n.render("아이콘만")
        case .text: L10n.render("글자만")
        case .both: L10n.render("아이콘과 글자")
        }
    }
    static func title(_ width: MirrorV4Look.Width) -> String {
        switch width {
        case .narrow: L10n.render("좁게")
        case .normal: L10n.render("보통")
        case .wide: L10n.render("넓게")
        }
    }
    static var v4EngineLabels: [String: String] {
        var labels: [String: String] = [:]
        for bar in MirrorV4Look.Bar.allCases {
            for item in bar.items { labels["v4." + item] = v4Title(bar, item) }
            labels["v4.bar." + bar.rawValue] = title(bar)
        }
        labels["v4.modeIcon"] = title(.icon)
        labels["v4.modeText"] = title(.text)
        labels["v4.modeBoth"] = title(MirrorV4Look.Mode.both)
        labels["v4.narrow"] = title(.narrow)
        labels["v4.normal"] = title(.normal)
        labels["v4.wide"] = title(MirrorV4Look.Width.wide)
        labels["v4.customize"] = L10n.render("막대 꾸미기")
        labels["v4.titleGroup"] = title(.title)
        labels["v4.mode"] = L10n.render("표시 방식")
        labels["v4.titleModes"] = L10n.render("제목 줄 표시 방식")
        labels["v4.widths"] = L10n.render("버튼 폭")
        labels["v4.widthTop"] = L10n.render("위 막대")
        labels["v4.widthBottom"] = L10n.render("아래 줄")
        labels["v4.widthTopTitle"] = L10n.render("위 막대 버튼 폭")
        labels["v4.widthBottomTitle"] = L10n.render("아래 줄 버튼 폭")
        labels["v4.hint"] = L10n.render("⌘K 안내")
        labels["v4.hintHelp"] = L10n.render("모든 명령 (⌘K)")
        labels["v4.rename"] = L10n.render("이름 바꾸기")
        let screen = ProductName.app + " Screen"
        labels["menu.about"] = L10n.render("\(screen)에 관하여")
        labels["menu.services"] = L10n.render("서비스|menu")
        labels["menu.hide"] = L10n.render("\(screen) 가리기|menu")
        labels["menu.hideOthers"] = L10n.render("기타 가리기")
        labels["menu.showAll"] = L10n.render("모두 보기")
        labels["menu.quit"] = L10n.render("\(screen) 종료")
        labels["menu.window"] = L10n.render("창|menu")
        labels["menu.close"] = L10n.render("닫기")
        labels["menu.minimize"] = L10n.render("최소화")
        labels["menu.zoom"] = L10n.render("확대/축소")
        labels["menu.fullScreen"] = L10n.render("전체 화면 전환")
        return labels
    }
    static let delayChoices: [Double] = [0, 0.1, 0.2, 0.5, 1]
}
