import AndroidRelayCore
import SwiftUI

struct NotificationPreferences: View {
    let root: ProductRoot
    let isVisible: Bool
    @ObservedObject private var prefs: ProductPreferences
    private let collection: ProductCollections
    @StateObject private var model: NotificationPreferenceModel
    @ObservedObject private var codes: SensitiveCodesAccess
    @ObservedObject private var copier: VerificationCodeCopier
    @State private var previewPolicy: NotificationPreviewPolicy
    @State private var search = ""
    @State private var target: NotificationAppTarget?

    init(root: ProductRoot, isVisible: Bool = true) {
        self.root = root
        self.isVisible = isVisible
        prefs = root.preferences
        collection = root.collections
        _previewPolicy = State(initialValue: root.collections.defaultPreviewPolicy)
        codes = root.sensitiveCodes
        copier = root.codeCopier
        _model = StateObject(
            wrappedValue: NotificationPreferenceModel(
                collection: root.collections, preferences: root.preferences,
                codes: root.sensitiveCodes))
    }

    var body: some View {
        Form {
            SettingsPageTopSection()
            Section(L10n.render("기본 알림 방식")) {
                Picker(
                    L10n.render("기본값"),
                    selection: Binding(
                        get: { prefs.policy.macNotificationMode }, set: { prefs.setMacNotificationMode($0) }
                    )
                ) {
                    ForEach(MacNotificationMode.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                }.settingsPopUp().disabled(!prefs.canEdit)
                    .settingsSearchTarget("notifications-default")
                Picker(
                    L10n.render("알림 미리보기"),
                    selection: Binding(
                        get: { previewPolicy },
                        set: {
                            collection.setDefaultPreviewPolicy($0)
                            previewPolicy = $0
                        }
                    )
                ) {
                    ForEach(NotificationPreviewChoice.all, id: \.self) { policy in
                        Text(NotificationPreviewChoice.title(policy)).tag(policy)
                    }
                }.settingsPopUp().disabled(!prefs.isAuthority)
                    .help(NotificationPreviewChoice.help)
                    .onReceive(collection.previewPolicyChanges) { _ in previewPolicy = collection.defaultPreviewPolicy }
                if codes.state != .notNeeded {
                    SensitiveCodesRow(
                        state: codes.state, working: codes.isWorking, error: codes.error?.localizedDescription,
                        authority: prefs.isAuthority, allow: { Task { await codes.allow() } },
                        cancel: codes.cancelRemembered
                    )
                    .settingsSearchTarget("notifications-codes")
                }
                VerificationCodeCopyRow(enabled: copier.enabled, authority: prefs.isAuthority) { copier.setEnabled($0) }
                    .settingsSearchTarget("notifications-codes-copy")
            }
            NotificationAutoDismissSection(collection: collection).disabled(!prefs.isAuthority)
                .settingsSearchTarget("notifications-auto-dismiss")
            Section {
                ForEach(model.apps) { app in
                    NotificationAppSettingsRow(
                        root: root, app: app, showsDestination: model.destinationIDs.contains(app.id),
                        onlyRow: model.onlyRowIDs.contains(app.id), sheet: $target)
                }
                if model.inventoryFailed {
                    LabeledContent(L10n.render("앱 목록을 불러오지 못했어요")) {
                        Button(L10n.render("다시 시도")) { Task { await model.loadInventory(collection) } }
                    }
                } else if model.apps.isEmpty {
                    if model.waitingForApps {
                        SettingsLoadingRow(title: L10n.render("앱 목록을 읽는 중"))
                    } else {
                        Text(L10n.render("표시할 앱이 없어요")).foregroundStyle(.secondary).frame(
                            minHeight: RelayMetrics.Size.compactRow)
                    }
                }
                if model.apps.count < model.matchCount {
                    LabeledContent("\(model.apps.count) / \(model.matchCount)") {
                        Button(L10n.render("더 보기")) { model.showMore() }
                    }
                }
            } header: {
                SettingsSectionHeader(title: L10n.render("앱별 알림")) {
                    RelaySearchField(text: $search, prompt: L10n.render("앱 검색"))
                        .frame(width: RelayMetrics.Size.workspaceSearch)
                }
            } footer: {
                Text(L10n.render("무음이나 전달 안 함을 골라도 목록과 폰의 알림은 유지돼요."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .settingsSearchTarget("notifications-apps")
        }
        .formStyle(.grouped)
        .sheet(item: $target) { NotificationAppSettingsSheet(root: root, target: $0) }
        .onReceive(collection.applicationAccess) { access in
            if let current = target, current.device != access.deviceID { target = nil }
        }
        .onChange(of: search) { _, value in model.setSearch(value) }
        .onAppear { model.setActive(isVisible) }
        .onChange(of: isVisible) { _, value in model.setActive(value) }
        .onDisappear { model.setActive(false) }
        .task(id: isVisible ? model.browsableDevice : nil) {
            guard isVisible else { return }
            await model.loadInventory(collection)
        }
    }
}

extension NotificationPreferences {
    fileprivate func sensitiveStatus(_ policy: NotificationPreviewPolicy) -> String {
        let rule: String
        switch policy {
        case .phoneDefault: rule = L10n.render("Mac은 폰이 공개로 표시한 알림만 내용을 보여요.")
        case .hideContent: rule = L10n.render("Mac은 모든 알림 내용을 숨겨요.")
        case .showContent: rule = L10n.render("Mac은 받은 알림 내용을 보여요.")
        }
        return rule + " " + L10n.render("앱별 설정은 유지돼요. Android가 숨긴 내용은 원문을 받지 못해요.")
    }
}

struct NotificationDeliveryContextMenu: View {
    @EnvironmentObject private var preferences: ProductPreferences
    let collection: ProductCollections
    let packageName: String
    let appName: String

    private var mode: MacNotificationMode? {
        collection.isNotificationEnabled(for: packageName)
            ? preferences.policy.macNotificationOverrides[packageName] : .off
    }

    var body: some View {
        Picker(
            L10n.render("이 앱 알림"),
            selection: Binding(
                get: { mode },
                set: { value in
                    guard preferences.isAuthority else { return }
                    collection.setMacNotificationMode(value, for: packageName, appName: appName)
                })
        ) {
            Text(L10n.render("기본값")).tag(MacNotificationMode?.none)
            Text(L10n.render("소리")).tag(MacNotificationMode?.some(.sound))
            Text(L10n.render("무음")).tag(MacNotificationMode?.some(.silent))
            Text(L10n.render("전달 안 함")).tag(MacNotificationMode?.some(.off))
        }
        .disabled(!preferences.canEdit)
    }
}

struct NotificationPreviewPolicyPicker: View {
    @EnvironmentObject private var preferences: ProductPreferences
    let collection: ProductCollections
    let packageName: String
    let appName: String
    @State private var revision = 0

    var body: some View {
        let _ = revision
        Picker(
            L10n.render("\(appName) 내용 미리보기"),
            selection: Binding(
                get: { collection.savedPreviewPolicy(for: packageName) },
                set: { policy in
                    guard preferences.isAuthority else { return }
                    collection.setPreviewPolicy(policy, for: packageName)
                    revision += 1
                })
        ) {
            Text(L10n.render("기본값")).tag(NotificationPreviewPolicy?.none)
            ForEach(NotificationPreviewChoice.all, id: \.self) { policy in
                Text(NotificationPreviewChoice.title(policy)).tag(NotificationPreviewPolicy?.some(policy))
            }
        }
        .disabled(!preferences.isAuthority)
        .onReceive(collection.previewPolicyChanges) { _ in revision += 1 }
        .accessibilityLabel(L10n.render("\(appName) 내용 미리보기"))
    }
}

struct VerificationCodeCopyRow: View {
    let enabled: Bool
    let authority: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { enabled }, set: set)) {
            SettingsExplanation(
                title: L10n.render("인증번호 자동 복사"),
                detail: L10n.render("인증번호가 오면 Mac에 바로 복사하고 화면 위에 잠깐 보여 줘요."))
        }
        .disabled(!authority)
    }
}

struct SensitiveCodesRow: View {
    let state: SensitiveCodesAccess.State
    let working: Bool
    let error: String?
    let authority: Bool
    let allow: () -> Void
    var cancel: () -> Void = {}

    var body: some View {
        SettingsAdaptiveRow {
            SettingsExplanation(title: L10n.render("인증번호 알림 받기"), detail: SensitiveCodesAccess.detail(state))
        } trailing: {
            if working {
                ProgressView().controlSize(.small)
            } else if state == .allowed {
                RelayStateLabel(state: .allowed)
            } else if state == .remembered {
                Button(L10n.render("허용 요청 취소"), action: cancel).disabled(!authority)
            } else {
                Button(L10n.render("허용"), action: allow)
                    .disabled(!authority)
                    .help(L10n.render("Android가 가린 인증번호를 \(ProductName.app)이 받게 해요."))
            }
        }
        if let error {
            Text(error).font(.caption).foregroundStyle(RelayStatusColor.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
