import AndroidRelayCore
import AppKit
import SwiftUI

extension ProductRoot {
    func settingsSearchLocation(_ item: SettingsSearchItem) -> SettingsLocation {
        if item.id == "bulk-enable", !enableAll.showsSettingsButtons(in: self) {
            return .init(page: .features, itemID: V4SettingsEntry.featureListTarget)
        }
        if item.id == "history-permission", !service.needsCallHistoryPermission {
            return V4SettingsEntry.featureLocation(.calls)
        }
        return V4SettingsEntry.searchLocation(
            item, profile: preferences.policy.mobileScreenProfile,
            style: uiControls.chrome.settings.style,
            opensProtectionSettings: ScreenProtectionStatusPresentation.displayed(
                mirror.protection,
                internet: protectionUsesInternet, hasSettingsTarget: mirror.protectionSettingsTarget != nil)?
                .opensPhoneSettings == true)
    }
}

public struct RelaySettingsView: View {
    private let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences
    private let service: ProductService
    @ObservedObject private var selection = SettingsSelectionState.shared
    @State private var windowVisible = false
    @StateObject private var content: SettingsWindowContent
    public init(root: ProductRoot) { self.init(root: root, content: SettingsWindowContent()) }
    init(root: ProductRoot, content: @autoclosure @escaping () -> SettingsWindowContent) {
        self.root = root
        _content = StateObject(wrappedValue: content())
        prefs = root.preferences
        service = root.service
    }
    public var body: some View {
        Group { if content.isKept { pages } else { Color.clear } }
            .frame(
                minWidth: RelayMetrics.Size.settingsWindowMinWidth,
                idealWidth: RelayMetrics.Size.settingsWindowIdealWidth, maxWidth: .infinity,
                minHeight: RelayMetrics.Size.settingsWindowMinHeight,
                idealHeight: RelayMetrics.Size.settingsWindowIdealHeight, maxHeight: .infinity
            )
            .background(WindowChromeConfigurator(opaqueToolbar: false, settingsNavigation: content))
            .focusedSceneObject(content)
            .background { AppVisibilityReporter(window: "settings") }
            .background(
                SettingsWindowSizing(
                    onVisibilityChange: { visible in
                        windowVisible = visible
                        if visible { SettingsNavigator.settingsWindowShown() }
                    }, onOpenChange: { content.windowChanged(open: $0) })
            )
            .environmentObject(prefs)
            .productAppearance(prefs.policy.appearance, accent: prefs.policy.accentColor)
    }

    private var pages: some View {
        NavigationSplitView(columnVisibility: $content.columns) {
            V4SettingsSidebar(prefs: prefs, service: service, notifications: root.localStatusNotifications, root: root)
                .toolbar(removing: .sidebarToggle)
                .relaySidebarColumn(.settings)
        } detail: {
            SettingsDetail {
                VStack(spacing: 0) {
                    SettingsLoadProblemNotice(prefs: prefs, reset: { root.resetInvalidSettings() })
                    V4SettingsDetail(root: root, location: selection.location, windowVisible: windowVisible) {
                        sharedPage($0)
                    }
                    .id(V4SettingsEntry.selected(selection.location, preferAppearance: false).rawValue)
                }
                .frame(minWidth: RelaySidebarWidth.settingsDetailMinimum, maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { TitlebarBand() }
            }
        }
        .toolbar(removing: .sidebarToggle)
        .modifier(RelayToolbarTitle())
    }

    @ViewBuilder private func sharedPage(_ page: SettingsPage) -> some View {
        switch page {
        case .general: general
        case .connection: SettingsConnectionPreferences(root: root, isVisible: windowVisible)
        case .features: SettingsFeaturesPage(root: root)
        case .screen: SettingsScreenPage(root: root, isVisible: windowVisible)
        case .calls: SettingsCallsPage(root: root)
        case .notifications: NotificationPreferences(root: root, isVisible: windowVisible)
        case .clipboard: clipboard
        case .files: files
        case .storage: SettingsStoragePage(root: root)
        case .privacyHelp: SettingsTroubleshooting(root: root, isVisible: windowVisible)
        }
    }

    private var general: some View {
        Form {
            SettingsPageTopSection()
            Section(L10n.render("언어")) {
                Picker(
                    L10n.render("앱 언어"),
                    selection: Binding(
                        get: { AppLocalization.shared.language },
                        set: { AppLocalization.shared.select($0) }
                    )
                ) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(verbatim: language.nativeName).tag(language)
                    }
                }.settingsPopUp().settingsSearchTarget("language")
            }
            SettingsStartupSection(
                loginItem: root.loginItem, startup: root.startup, prefs: prefs, isVisible: windowVisible)
            if root.isPhone {
                Section(L10n.render("앱 정보")) {
                    LabeledContent(L10n.render("Mac 앱 버전"), value: MacAppVersion.display)
                        .textSelection(.enabled).settingsSearchTarget("app-version")
                    CompanionUpdateSection(root: root)
                }
            } else {
                AppUpdateSection(root: root, update: root.appUpdate)
            }
            if !root.isPhone {
                GuideSettingsSection(guides: root.guidePreferences)
                    .settingsSearchTarget("guides")
            }
            Section(L10n.render("고급")) {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Text(L10n.render("개발자 모드"))
                    NativeHelp(
                        title: L10n.render("개발자 모드"),
                        text:
                            L10n.render(
                                "화면의 설명과 진단 정보를 바로 바꿔요. 통화와 전송 중인 파일은 다시 시작하지 않아요. 연결 고급 설정의 화면 연결 방식을 바꾸면 화면 연결만 다시 시작돼요. Android 시스템의 개발자 옵션과는 별개예요."
                            )
                    )
                    Spacer(minLength: 0)
                    Toggle(
                        L10n.render("개발자 모드"),
                        isOn: Binding(get: { prefs.policy.developer }, set: { prefs.setDeveloper($0) })
                    )
                    .settingsSwitchOnly().disabled(!prefs.canEdit)
                }.settingsSearchTarget("developer")
            }
            if !prefs.isAuthority {
                Button(L10n.render("\(ProductName.app) 설정")) { SettingsNavigator.open(.general, inParent: true) }
                    .settingsTrailing()
            }
        }.formStyle(.grouped)
    }
    private var clipboard: some View {
        Form {
            SettingsPageTopSection()
            Section {
                SettingsFeatureOffNotice(prefs: prefs, feature: .clipboard).settingsSearchTarget("clipboard-feature")
                Toggle(
                    L10n.render("클립보드 자동 공유"),
                    isOn: Binding(
                        get: { prefs.policy.automaticClipboard }, set: { prefs.setAutomaticClipboard($0) })
                )
                .disabled(!prefs.canEdit || !prefs.policy.permits(.clipboard))
                .settingsSearchTarget("clipboard-automatic")
            }
            Section(L10n.render("공유 방향")) {
                ForEach(ClipboardDirection.allCases, id: \.self) { direction in
                    Toggle(
                        direction.title,
                        isOn: Binding(
                            get: {
                                direction == .macToPhone
                                    ? prefs.policy.clipboardMacToPhone : prefs.policy.clipboardPhoneToMac
                            },
                            set: { prefs.setClipboardDirection(direction, enabled: $0) }))
                }
            }.disabled(!prefs.canEdit || !prefs.policy.permits(.clipboard)).settingsSearchTarget("clipboard-direction")
            ClipboardHistoryStorageSettings(root: root)
            SettingsClipboardCaptureSection(service: service)
        }.formStyle(.grouped)
    }
    private var files: some View {
        Form {
            SettingsPageTopSection()
            FileFeatureNotices(prefs: prefs)
            Section(L10n.render("파일 저장")) {
                SettingsReceiveFolderRows(folder: root.receiveFolderSettings, report: service.report)
            }
        }.formStyle(.grouped)
    }
}

@MainActor final class SettingsWindowContent: ObservableObject {
    @Published private(set) var isKept = true
    @Published var columns: NavigationSplitViewVisibility = .all
    var sidebarVisible: Bool { columns != .detailOnly }
    func toggleSidebar() { columns = sidebarVisible ? .detailOnly : .all }
    private let delay: Duration
    private var release: Task<Void, Never>?
    init(delay: Duration = .seconds(60)) { self.delay = delay }

    func windowChanged(open: Bool) {
        release?.cancel()
        release = nil
        guard !open else {
            if !isKept { isKept = true }
            return
        }
        release = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.isKept = false
        }
    }
}

enum MacAppVersion {
    static let display: String = {
        let info = Bundle.main.infoDictionary
        return shown(info?["CFBundleShortVersionString"] as? String)
    }()
    static func shown(_ versionName: String?) -> String {
        let name = versionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "--" : name
    }
}

public enum MacAboutPanel {
    public static var title: String { L10n.render("\(ProductName.app)에 관하여") }
    @MainActor public static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationVersion: MacAppVersion.display, .version: ""])
    }
}

enum SettingsPrivacyCopy {
    static var storage: String {
        L10n.render(
            "허용한 로컬 연결이나 종단간 암호화된 인터넷 연결을 사용해요. 알림은 메모리에만 두어요. 문자, 통화, 연락처와 사진, 파일 목록은 이 Mac에 암호화해 저장하고, 받은 문자 본문은 열어 본 대화만 저장해요. 이 Mac에는 앱 아이콘, 작은 사진 미리보기, 클립보드 기록도 저장하고, 문자 임시 저장본과 아직 보내지 못한 문자는 암호화해 저장해요. 알림에 쓴 답장은 보낼 때까지 저장하고, 보내지 못한 답장은 최대 7일 동안 남아요. 페어링 키는 이 Mac과 폰에 각각 암호화해 저장해요. 전송 임시 사본은 따로 두며, 진단 로그에는 전화번호, 본문, 키를 넣지 않아요."
        )
    }
    static var cacheClearDetail: String {
        L10n.render(
            "알림 메모리와 저장한 문자, 통화, 연락처, 사진, 파일 목록, 아이콘, 사진 미리보기 캐시를 비워요. 페어링, 내려받은 파일, 클립보드 기록, 문자 임시 저장본, 보내지 못한 문자와 알림 답장은 그대로 둬요."
        )
    }
}

private struct FileFeatureNotices: View {
    @ObservedObject var prefs: ProductPreferences
    @Environment(\.settingsV4) private var v4
    var body: some View {
        if !v4 {
            Section {
                VStack(spacing: RelayMetrics.Spacing.l) {
                    SettingsFeatureOffNotice(prefs: prefs, feature: .photos)
                    SettingsFeatureOffNotice(prefs: prefs, feature: .files)
                }.settingsSearchTarget("file-features")
            }
        }
    }
}

struct RelayToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.toolbar(removing: .title) } else { content }
    }
}
