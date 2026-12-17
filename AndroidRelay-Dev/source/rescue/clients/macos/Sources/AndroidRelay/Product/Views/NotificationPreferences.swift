import AndroidRelayCore
import SwiftUI

struct NotificationPreferences: View {
    let root: ProductRoot
    let isVisible: Bool
    @ObservedObject private var prefs: ProductPreferences
    private let collection: ProductCollections
    @StateObject private var model: NotificationPreferenceModel
    @State private var previewPolicy: NotificationPreviewPolicy
    @State private var search = ""

    init(root: ProductRoot, isVisible: Bool = true) {
        self.root = root
        self.isVisible = isVisible
        prefs = root.preferences
        collection = root.collections
        _previewPolicy = State(initialValue: root.collections.defaultPreviewPolicy)
        _model = StateObject(
            wrappedValue: NotificationPreferenceModel(
                collection: root.collections, preferences: root.preferences, service: root.service))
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
                if model.sensitiveNotificationAccess != .notNeeded {
                    SettingsAdaptiveRow {
                        SettingsExplanation(
                            title: L10n.render("인증번호 알림 받기"),
                            detail: model.sensitiveNotificationAccess == .allowed
                                ? L10n.render("허용했어요.")
                                : model.sensitiveNotificationAccess == .notAllowed
                                    ? L10n.render("Android가 인증번호 알림을 가려서 보내고 있어요.")
                                    : L10n.render("폰을 USB로 연결하거나 같은 Wi-Fi에 두면 허용할 수 있어요."))
                    } trailing: {
                        if model.isUpdatingSensitiveNotificationAccess {
                            ProgressView().controlSize(.small)
                        } else if model.sensitiveNotificationAccess != .allowed {
                            Button(L10n.render("허용")) { Task { await model.allowSensitiveNotifications() } }
                                .disabled(!prefs.isAuthority || model.sensitiveNotificationAccess == .unavailable)
                        }
                    }
                    if let error = model.sensitiveNotificationError {
                        Text(error.localizedDescription).font(.caption).foregroundStyle(RelayStatusColor.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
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
