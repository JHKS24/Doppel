import AndroidRelayCore
import SwiftUI

struct NotificationPreferences: View {
    let root: ProductRoot
    let isVisible: Bool
    @ObservedObject private var prefs: ProductPreferences
    private let collection: ProductCollections
    @StateObject private var model: NotificationPreferenceModel
    @ObservedObject private var codes: SensitiveCodesAccess
    @State private var previewPolicy: NotificationPreviewPolicy
    @State private var search = ""

    init(root: ProductRoot, isVisible: Bool = true) {
        self.root = root
        self.isVisible = isVisible
        prefs = root.preferences
        collection = root.collections
        _previewPolicy = State(initialValue: root.collections.defaultPreviewPolicy)
        codes = root.sensitiveCodes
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
                }.disabled(!prefs.isAuthority)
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
                }.disabled(!prefs.isAuthority)
                    .help(NotificationPreviewChoice.help)
                    .onReceive(collection.previewPolicyChanges) { _ in previewPolicy = collection.defaultPreviewPolicy }
                if codes.state != .notNeeded {
                    SensitiveCodesRow(
                        state: codes.state, working: codes.isWorking, error: codes.error?.localizedDescription,
                        authority: prefs.isAuthority
                    ) { Task { await codes.allow() } }
                }
            }
            NotificationAutoDismissSection(collection: collection).disabled(!prefs.isAuthority)
                .settingsSearchTarget("notifications-auto-dismiss")
            Section(L10n.render("앱별 알림")) {
                TextField(L10n.render("앱 검색"), text: $search)
                ForEach(model.apps) { app in
                    NotificationAppSettingsRow(root: root, collection: collection, app: app)
                }
                if model.isLoading { ProgressView().controlSize(.small) }
                if model.apps.count < model.matchCount {
                    HStack {
                        Button(L10n.render("더 보기")) { model.showMore() }
                        Text("\(model.apps.count) / \(model.matchCount)").foregroundStyle(.secondary)
                    }
                }
                if model.apps.isEmpty && !model.isLoading {
                    Text(L10n.render("표시할 앱이 없어요")).foregroundStyle(.secondary)
                }
            }
            .settingsSearchTarget("notifications-apps")
            NotificationDestinationSection(
                hub: root.uiControls, apps: model.apps,
                discovered: collection.applications.map(\.packageName))
            Text(L10n.render("무음이나 전달 안 함을 골라도 목록과 폰의 알림은 유지돼요."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .onChange(of: search) { _, value in model.setSearch(value) }
        .onAppear { model.setActive(isVisible) }
        .onChange(of: isVisible) { _, value in model.setActive(value) }
        .onDisappear { model.setActive(false) }
        .task(id: isVisible) {
            guard isVisible else { return }
            if collection.applications.isEmpty, root.service.allows(.screen) {
                await collection.apps(loadIcons: false)
            }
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

    private var mode: MacNotificationMode {
        collection.isNotificationEnabled(for: packageName)
            ? preferences.policy.notificationMode(for: packageName) : .off
    }

    var body: some View {
        Picker(
            L10n.render("이 앱 알림"),
            selection: Binding(
                get: { mode },
                set: { value in
                    guard preferences.isAuthority else { return }
                    collection.setNotificationEnabled(true, for: packageName)
                    preferences.setMacNotificationMode(value, for: packageName, appName: appName)
                })
        ) {
            Text(L10n.render("소리")).tag(MacNotificationMode.sound)
            Text(L10n.render("무음")).tag(MacNotificationMode.silent)
            Text(L10n.render("전달 안 함")).tag(MacNotificationMode.off)
        }
        .disabled(!preferences.isAuthority)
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
                get: { collection.previewPolicy(for: packageName) },
                set: { policy in
                    guard preferences.isAuthority else { return }
                    collection.setPreviewPolicy(policy, for: packageName)
                    revision += 1
                })
        ) {
            ForEach(NotificationPreviewChoice.all, id: \.self) { policy in
                Text(NotificationPreviewChoice.title(policy)).tag(policy)
            }
        }
        .disabled(!preferences.isAuthority)
        .accessibilityLabel(L10n.render("\(appName) 내용 미리보기"))
    }
}

struct SensitiveCodesRow: View {
    let state: SensitiveCodesAccess.State
    let working: Bool
    let error: String?
    let authority: Bool
    let allow: () -> Void

    var body: some View {
        SettingsAdaptiveRow {
            SettingsExplanation(title: L10n.render("인증번호 알림 받기"), detail: SensitiveCodesAccess.detail(state))
        } trailing: {
            if working {
                ProgressView().controlSize(.small)
            } else if state != .allowed, state != .remembered {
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
