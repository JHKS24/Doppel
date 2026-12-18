import AndroidRelayCore
import SwiftUI

public struct RelayShellCommands: Commands {
    private let root: ProductRoot
    @ObservedObject private var navigation = ShellNavigation.shared
    @ObservedObject private var mirror: MirroringController
    @ObservedObject private var service: ProductService
    @ObservedObject private var audio: AudioSharingController
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var protection: ScreenProtectionController
    @ObservedObject private var hold: PhoneHoldLift
    public init(root: ProductRoot) {
        self.root = root
        mirror = root.mirror
        service = root.service
        audio = root.audio
        pairings = root.pairings
        protection = root.mirror.protection
        hold = root.phoneHoldLift
    }
    private var guardCommand: PhoneMenuGuardCommand {
        PhoneMenuGuardCommand(
            phase: protection.phase, enabled: protection.enabled, hasOwners: protection.hasOwners,
            adbRequestable: PhoneMenuGuardCommand.requestable(service.adbFeatureStates[.screenCover]),
            openingFailed: protection.openingFailure != nil)
    }
    private var pauseCommand: PhoneMenuPauseCommand {
        PhoneMenuPauseCommand(phase: service.phase, connected: service.isConnected, hasProblem: service.problem != nil)
    }
    private var screenPresentation: ShellScreenPresentation {
        ShellScreenPresentation(
            requested: mirror.wantsScreen || mirror.state.isActive,
            connectAction: service.isConnected
                ? nil
                : PhoneConnectAction.resolve(paired: pairings.hasSavedDevice, phase: service.phase))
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
            Button(navigation.sidebarVisible ? L10n.render("사이드바 숨기기") : L10n.render("사이드바 보기")) {
                navigation.sidebarVisible.toggle()
            }.keyboardShortcut(ShellSidebarShortcut.key, modifiers: ShellSidebarShortcut.modifiers)
        }
        CommandGroup(after: .textEditing) {
            Button(L10n.render("검색")) { ShellSearchFocus.focus() }
                .keyboardShortcut("f", modifiers: .command)
        }
        CommandMenu(L10n.render("폰 조작")) {
            Button(screenPresentation.commandTitle) {
                root.performShellScreenAction(toggling: true)
            }.keyboardShortcut(.return, modifiers: .command)
            Button(L10n.render("폰 화면 켜기")) { Task { await root.wakePhoneScreen() } }.disabled(!service.allows(.screen))
            if let command = PhoneHoldPresentation.reconnect(
                held: hold.held, offered: hold.offered, phase: service.phase)
            {
                Button(PhoneHoldPresentation.title(command)) {
                    if command == .lift {
                        ConnectionControlsRunner.perform(.liftPhoneHold, service: service)
                    } else {
                        Task { await service.reconnect() }
                    }
                }
            }
            Divider()
            Button(guardCommand.title) {
                guardCommand.perform(on: protection)
            }.disabled(!guardCommand.isEnabled)
            if !pauseCommand.resumes {
                Button(pauseCommand.title) { service.pause() }.disabled(!pauseCommand.isEnabled)
            }
            Button(L10n.render("연결 끊기")) { service.disconnect() }.disabled(service.phase == .disconnected)
            Button(
                service.debuggingState?.wirelessEnabled == true ? L10n.render("무선 디버깅 끄기") : L10n.render("무선 디버깅 켜기")
            ) {
                Task {
                    await service.setPhoneDebugging(service.debuggingState?.wirelessEnabled != true, scope: .wireless)
                }
            }.disabled(
                service.debuggingBusy || !service.canControlWirelessDebugging
                    || service.debuggingState?.wirelessEnabled == nil)
            Button(service.debuggingState?.anyEnabled == true ? L10n.render("전체 디버깅 끄기") : L10n.render("전체 디버깅 켜기")) {
                Task { await service.setPhoneDebugging(service.debuggingState?.anyEnabled != true, scope: .all) }
            }.disabled(
                service.debuggingBusy || !service.isConnected || !service.supportsFullDebuggingControl
                    || service.debuggingState?.anyEnabled == nil)
            Divider()
            Button(audio.isRequested ? L10n.render("오디오 공유 끄기") : L10n.render("이 Mac에서 듣기")) {
                root.toggleAudio()
            }.disabled(
                !SidebarPlaybackPresentation.canToggleAudio(
                    requested: audio.isRequested,
                    screenAllowed: service.allows(.screen), routeAvailable: service.playbackRoute != nil))
        }
        CommandGroup(replacing: .help) {
            Button(L10n.render("도우미에게 묻기")) {
                if AIConnections.shared.selected != nil {
                    APIChatWindow.shared.open()
                } else {
                    HelperPanelPresenter.shared.open(root: root, from: .shortcut)
                }
            }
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
    private var settling: Bool { (phase == .preparing && !openingFailed) || phase == .restoring }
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
            Grid(
                alignment: .leading, horizontalSpacing: RelayMetrics.Spacing.xxxl,
                verticalSpacing: RelayMetrics.Spacing.l
            ) {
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
                        Text(L10n.render("이 화면에서")).font(.headline).gridCellColumns(2).padding(
                            .top, RelayMetrics.Spacing.m)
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
                    Text(L10n.render("폰 화면 회전 (가로/세로 전환)"))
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
            HStack {
                Spacer()
                Button(L10n.render("완료")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(RelayMetrics.Spacing.xxxl).frame(
            minWidth: RelayMetrics.Size.shellShortcutSheet, idealWidth: RelayMetrics.Size.shellShortcutSheet)
    }
}
