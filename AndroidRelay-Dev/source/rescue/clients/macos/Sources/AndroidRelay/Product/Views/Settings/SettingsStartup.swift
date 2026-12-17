import AndroidRelayCore
import SwiftUI

struct StartAtLoginPresentation: Equatable {
    let isOn: Bool
    let canToggle: Bool
    let note: String?
    let needsApproval: Bool

    init(state: LoginItemController.State, requested: Bool, busy: Bool) {
        isOn = state == .enabled
        canToggle = !busy && state != .checking && state != .unavailable
        needsApproval = state == .requiresApproval
        switch state {
        case .requiresApproval: note = L10n.render("시스템 설정에서 허용이 필요해요.")
        case .unavailable: note = L10n.render("로그인 항목을 찾지 못했어요. 앱을 다시 설치해 주세요.")
        case .failed: note = requested ? L10n.render("로그인 시 시작을 켜지 못했어요.") : L10n.render("로그인 시 시작을 끄지 못했어요.")
        case .checking, .enabled, .disabled: note = nil
        }
    }
}

struct AutomaticRelaunchPresentation: Equatable {
    let isOn: Bool
    let note: String?

    init(state: AppLifecycleJournal.State, storageFailed: Bool) {
        isOn = state.automaticRelaunch && !state.relaunchStopped
        if state.automaticRelaunch && state.relaunchStopped {
            note = L10n.render("반복 종료로 자동 재시작을 멈췄어요. 다시 켜면 처음부터 적용해요.")
        } else if storageFailed {
            note = L10n.render("시작 상태를 저장하지 못했어요.")
        } else {
            note = nil
        }
    }
}

struct SettingsStartupSection: View {
    @ObservedObject var loginItem: LoginItemController
    @ObservedObject var startup: StartupController
    @ObservedObject var prefs: ProductPreferences
    let isVisible: Bool

    private var login: StartAtLoginPresentation {
        StartAtLoginPresentation(state: loginItem.state, requested: loginItem.requestedEnabled, busy: loginItem.busy)
    }
    private var relaunch: AutomaticRelaunchPresentation {
        AutomaticRelaunchPresentation(state: startup.state, storageFailed: startup.storageFailed)
    }

    var body: some View {
        Section(L10n.render("시작")) {
            Toggle(
                L10n.render("로그인 시 시작"),
                isOn: Binding(get: { login.isOn }, set: { value in Task { await loginItem.setEnabled(value) } })
            )
            .settingsSwitch()
            .help(L10n.render("Mac에 로그인하면 \(ProductName.app)을 자동으로 시작해요."))
            .disabled(!login.canToggle || !prefs.isAuthority)
            .settingsSearchTarget("login-start")
            if let note = login.note {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                    Label(note, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if login.needsApproval {
                        Button(L10n.render("시스템 설정 열기")) { loginItem.openSettings() }.fixedSize().settingsTrailing()
                    }
                }
            }
            Toggle(
                L10n.render("예기치 않게 종료되면 다시 열기"),
                isOn: Binding(
                    get: { relaunch.isOn }, set: { value in Task { await startup.setAutomaticRelaunch(value) } })
            )
            .settingsSwitch()
            .help(L10n.render("10분 안에 두 번까지 다시 열어요. 그래도 종료되면 멈춰요."))
            .disabled(!prefs.isAuthority)
            .settingsSearchTarget("relaunch")
            if let note = relaunch.note {
                Label(note, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { loginItem.refresh() }
        .onChange(of: isVisible) { _, visible in if visible { loginItem.refresh() } }
    }
}
