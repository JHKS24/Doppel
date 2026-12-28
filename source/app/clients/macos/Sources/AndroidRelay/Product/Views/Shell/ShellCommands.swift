import AndroidRelayCore
import SwiftUI

public struct RelayShellCommands: Commands {
    private let root: ProductRoot
    @ObservedObject private var navigation = ShellNavigation.shared
    @FocusedObject private var settings: SettingsWindowContent?
    @ObservedObject private var observation: ShellCommandsObservation
    private let service: ProductService
    public init(root: ProductRoot) {
        self.root = root
        service = root.service
        observation = root.shellCommands
    }
    private var visible: ShellCommandsObservation.Visible { observation.visible }
    private var screenPresentation: ShellScreenPresentation {
        ShellScreenPresentation(
            requested: visible.screenRequested, connectAction: visible.connected ? nil : visible.connect)
    }
    public var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(MacAboutPanel.title) { MacAboutPanel.show() }
            Button(L10n.render("업데이트 확인")) { root.appUpdate.checkFromMenu() }
        }
        CommandGroup(replacing: .sidebar) {
            ForEach(ShellSection.allCases) { section in
                Button(section.title) { root.showMainSection(section) }
                    .keyboardShortcut(KeyEquivalent(section.shortcut.first!), modifiers: .command)
            }
            Button(L10n.render("Dopp 알림")) { DoppActivityWindow.shared.open(root) }
                .keyboardShortcut(DoppActivityWindow.shortcut, modifiers: DoppActivityWindow.shortcutModifiers)
            Divider()
            Button(
                (settings?.sidebarVisible ?? navigation.sidebarVisible)
                    ? L10n.render("사이드바 숨기기") : L10n.render("사이드바 보기")
            ) {
                if let settings {
                    settings.toggleSidebar()
                } else if let key = NSApp.keyWindow, key !== navigation.mainWindow {
                    NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                } else {
                    navigation.sidebarVisible.toggle()
                }
            }.keyboardShortcut(ShellSidebarShortcut.key, modifiers: ShellSidebarShortcut.modifiers)
        }
        CommandGroup(after: .textEditing) {
            Button(L10n.render("검색")) {
                if !ShellSearchFocus.focus(), navigation.selection == .home, NSApp.keyWindow === navigation.mainWindow {
                    root.showQuickAccess()
                }
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        CommandMenu(L10n.render("폰 조작")) {
            Button(screenPresentation.commandTitle) {
                root.performShellScreenAction(toggling: true)
            }.keyboardShortcut(.return, modifiers: .command).disabled(!screenPresentation.isEnabled)
            Button(L10n.render("폰 화면 켜기")) {
                onSamePhone({ root.service.mainDeviceID }) { await root.wakePhoneScreen() }
            }.disabled(!visible.screenAllowed)
            if let command = visible.reconnect {
                if command == .lift {
                    Button(PhoneHoldPresentation.title(command)) {
                        ConnectionControlsRunner.perform(.liftPhoneHold, service: service)
                    }
                } else {
                    Button(visible.connect.title) { visible.connect.perform(service: service) }
                }
            }
            Divider()
            Button(visible.cover.title) {
                visible.cover.perform(on: root.mirror.protection)
            }.disabled(!visible.cover.isEnabled)
            if !visible.pause.resumes {
                Button(visible.pause.title) { service.pause() }.disabled(!visible.pause.isEnabled)
            }
            Button(L10n.render("연결 끊기")) { service.disconnect() }.disabled(visible.phase == .disconnected)
            if visible.developer {
                Button(service.debuggingIsOn(.wireless) == true ? L10n.render("무선 디버깅 끄기") : L10n.render("무선 디버깅 켜기")) {
                    onSamePhone({ service.mainDeviceID }) { await service.switchDebugging(.wireless) }
                }.disabled(!service.canSwitchDebugging(.wireless))
                Button(service.debuggingIsOn(.usb) == true ? L10n.render("USB 디버깅 끄기") : L10n.render("USB 디버깅 켜기")) {
                    onSamePhone({ service.mainDeviceID }) { await service.switchDebugging(.usb) }
                }.disabled(!service.canSwitchDebugging(.usb))
            }
            Divider()
            Button(visible.audioRequested ? L10n.render("오디오 공유 끄기") : L10n.render("이 Mac에서 듣기")) {
                root.toggleAudio()
            }.disabled(!visible.canToggleAudio)
        }
        CommandGroup(replacing: .help) {
            Button(L10n.render("도우미에게 묻기")) { HelperPanelPresenter.shared.open(root: root, from: .shortcut) }
                .keyboardShortcut("/", modifiers: [.command, .option])
            Button(L10n.render("API 관리")) { APIManagerWindow.shared.open() }
            Button(L10n.render("키보드 단축키")) { navigation.showShortcuts() }
            Button(L10n.render("문제 해결 열기")) { SettingsNavigator.open(.help) }
        }
    }
}

struct PhoneMenuGuardCommand: Equatable {
    let phase: ScreenProtectionController.Phase
    let enabled: Bool
    let hasOwners: Bool
    var adbRequestable: Bool = false
    var openingFailed: Bool = false
    enum Press: Equatable { case release, requestADBEnable, retry }
    var press: Press { releases ? .release : adbRequestable ? .requestADBEnable : .retry }
    @MainActor func perform(on protection: ScreenProtectionController) {
        switch press {
        case .release: protection.releaseForLocalUse()
        case .requestADBEnable: protection.requestADBEnable()
        case .retry: protection.retry()
        }
    }
    var releases: Bool { phase == .protected }
    var title: String { releases ? L10n.render("가리기 해제") : L10n.render("폰 화면 가리기") }
    var settling: Bool { (phase == .preparing && !openingFailed) || phase == .restoring }
    var isEnabled: Bool {
        releases || (hasOwners && enabled && !settling)
            || (adbRequestable && hasOwners && enabled && !settling)
    }
    static func requestable(_ availability: ADBFeatureAvailability?) -> Bool {
        availability == .unavailable(.wirelessDebuggingOff, .requestEnable)
    }
}

struct PhoneMenuPauseCommand: Equatable {
    let phase: ConnectionPhase
    let connected: Bool
    let hasProblem: Bool
    var resumes: Bool { phase == .paused }
    var title: String {
        resumes ? L10n.render("다시 연결") : L10n.render("1시간 멈춤")
    }
    var isEnabled: Bool {
        resumes || MenuBarConnectionActions(phase: phase, connected: connected, hasProblem: hasProblem).pause
    }
}

enum ShellSidebarShortcut {
    static let key: KeyEquivalent = "s"
    static let modifiers: EventModifiers = [.control, .command]
    static let display = "⌃⌘S"
}

enum ShellScreenShortcuts {
    struct Row: Equatable {
        let title: String
        let keys: String
    }

    @MainActor static var everywhere: [Row] {
        [
            Row(title: L10n.render("전화 또는 문자"), keys: QuickAccess.shortcutDisplay),
            Row(title: L10n.render("도우미에게 묻기"), keys: HelperHotKey.shortcutDisplay),
        ]
    }

    static func rows(for section: ShellSection) -> [Row] {
        switch section {
        case .messages: [Row(title: L10n.render("새 문자"), keys: "⌘N"), refresh]
        case .calls, .apps, .photos, .files: [refresh]
        case .clipboard: [Row(title: L10n.render("지금 Mac 클립보드 보내기"), keys: "⇧⌘C")]
        case .home, .notifications: []
        }
    }

    private static var refresh: Row { Row(title: L10n.render("새로고침"), keys: "⌘R") }
}

struct ShellKeyboardShortcuts: View {
    var section: ShellSection = .home
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            Text(L10n.render("키보드 단축키")).font(.title2.bold())
            ViewThatFits(in: .vertical) {
                shortcuts
                ScrollView { shortcuts.frame(maxWidth: .infinity, alignment: .leading) }
            }
            HStack {
                Spacer()
                EscapeCloseButton { dismiss() }
                Button(L10n.render("완료")) { dismiss() }.relayDefaultAction()
            }
        }.padding(RelayMetrics.Spacing.xxxl).frame(
            minWidth: RelayMetrics.Size.shellShortcutSheet, idealWidth: RelayMetrics.Size.shellShortcutSheet
        )
        .frame(maxHeight: RelayShellWindowLayout.defaultHeight)
    }

    private var shortcuts: some View {
        Grid(alignment: .leading, horizontalSpacing: RelayMetrics.Spacing.xxxl, verticalSpacing: RelayMetrics.Spacing.m)
        {
            GridRow { Text(L10n.render("어느 앱에서나")).font(.headline).gridCellColumns(2) }
            ForEach(ShellScreenShortcuts.everywhere, id: \.keys) { row in
                GridRow {
                    Text(row.title)
                    Text(row.keys).foregroundStyle(.secondary)
                }
            }
            GridRow { Text(ProductName.app).font(.headline).gridCellColumns(2).padding(.top, RelayMetrics.Spacing.m) }
            ForEach(ShellSection.allCases) { section in
                GridRow {
                    Text(section.title)
                    Text("⌘" + section.shortcut).foregroundStyle(.secondary)
                }
            }
            GridRow {
                Text(L10n.render("Dopp 알림"))
                Text(DoppActivityWindow.shortcutDisplay).foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("폰 화면 열기/닫기"))
                Text("⌘Return").foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("사이드바 보기/숨기기"))
                Text(ShellSidebarShortcut.display).foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("검색"))
                Text("⌘F").foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("설정"))
                Text("⌘,").foregroundStyle(.secondary)
            }
            let screen = ShellScreenShortcuts.rows(for: section)
            if !screen.isEmpty {
                GridRow {
                    Text(L10n.render("이 화면에서")).font(.headline).gridCellColumns(2).padding(.top, RelayMetrics.Spacing.m)
                }
                ForEach(screen, id: \.keys) { row in
                    GridRow {
                        Text(row.title)
                        Text(row.keys).foregroundStyle(.secondary)
                    }
                }
            }
            GridRow {
                Text(L10n.render("폰 화면 창")).font(.headline).gridCellColumns(2).padding(.top, RelayMetrics.Spacing.m)
            }
            GridRow {
                Text(L10n.render("홈"))
                Text("⌥⌘1").foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("최근 앱"))
                Text("⌥⌘2").foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("폰 화면 돌리기"))
                Text("⌥⌘3").foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("폰 화면 가리기"))
                Text("⌥⌘4").foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("곁 서랍"))
                Text("⌥⌘5").foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("더 보기"))
                Text("⌥⌘0").foregroundStyle(.secondary)
            }
            GridRow {
                Text(L10n.render("뒤로"))
                Text("Esc").foregroundStyle(.secondary)
            }
        }
    }
}
