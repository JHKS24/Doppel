import AndroidRelayCore
import SwiftUI

struct NotificationAppTarget: Identifiable {
    let app: NotificationSource
    let device: String?
    let showsDestination: Bool
    var onlyRow = false
    var id: String { app.id }
    var showsAppChoices: Bool { !separate || onlyRow }
    var key: NotificationCustomizationKey? { device.map(app.customizationKey(device:)) }
    var separate: Bool {
        app.sourceIsCurrentProfile == false || (app.sourceProfileID != nil && app.sourceIsCurrentProfile != true)
    }

    var profileName: String? {
        guard separate else { return nil }
        switch app.sourceProfileKind {
        case "dual": return L10n.render("듀얼 메신저")
        case "secure": return L10n.render("보안 폴더")
        default: return L10n.render("별도 프로필")
        }
    }

    func status(
        mode: MacNotificationMode, preview: NotificationPreviewPolicy, destination: NotificationDestination,
        customization: NotificationCustomization
    ) -> String {
        var parts: [String] = []
        if let profileName { parts.append(profileName) }
        let destination = separate && destination != .phoneOnly ? NotificationDestination.both : destination
        parts.append(RelayControlPresentation.title(destination))
        if destination != .phoneOnly {
            parts.append(mode.title)
            parts.append(NotificationPreviewChoice.title(customization.hideContent ? .hideContent : preview))
        }
        return parts.joined(separator: ", ")
    }
}

struct NotificationAppSettingsRow: View {
    let root: ProductRoot
    let app: NotificationSource
    let showsDestination: Bool
    let onlyRow: Bool
    @EnvironmentObject private var prefs: ProductPreferences
    @ObservedObject private var store: NotificationCustomizationStore
    @ObservedObject private var destinations: NotificationPolicyModel
    @Binding var sheet: NotificationAppTarget?
    @State private var preview: NotificationPreviewPolicy

    init(
        root: ProductRoot, app: NotificationSource, showsDestination: Bool, onlyRow: Bool,
        sheet: Binding<NotificationAppTarget?>
    ) {
        self.root = root
        self.app = app
        self.showsDestination = showsDestination
        self.onlyRow = onlyRow
        _sheet = sheet
        store = root.collections.notificationCustomizations
        destinations = root.uiControls.notifications
        _preview = State(initialValue: root.collections.previewPolicy(for: app.packageName))
    }

    var body: some View {
        let target = NotificationAppTarget(
            app: app, device: app.deviceID ?? root.service.mainDeviceID,
            showsDestination: showsDestination, onlyRow: onlyRow)
        let customization =
            target.key.map { store.customization(for: $0, isCurrentProfile: app.sourceIsCurrentProfile) }
            ?? NotificationCustomization()
        let mode =
            root.collections.isNotificationEnabled(for: app.packageName)
            ? prefs.policy.notificationMode(for: app.packageName) : .off
        let state = target.status(
            mode: mode, preview: preview, destination: destinations.policy(for: app.packageName).destination,
            customization: customization)
        Button {
            sheet = target
        } label: {
            HStack(spacing: RelayMetrics.Spacing.l) {
                NotificationAppIcon(source: app, collection: root.collections, edge: RelayMetrics.Size.control)
                SettingsExplanation(title: customization.displayName ?? app.appName, detail: state)
                Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!target.showsAppChoices && !showsDestination && target.key == nil)
        .onReceive(root.collections.previewPolicyChanges) { _ in
            preview = root.collections.previewPolicy(for: app.packageName)
        }
    }
}

struct NotificationAppSettingsSheet: View {
    let root: ProductRoot
    let target: NotificationAppTarget
    @ObservedObject private var destinations: NotificationPolicyModel
    @ObservedObject private var store: NotificationCustomizationStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false

    init(root: ProductRoot, target: NotificationAppTarget) {
        self.root = root
        self.target = target
        destinations = root.uiControls.notifications
        store = root.collections.notificationCustomizations
    }

    private var app: NotificationSource { target.app }
    private var phoneOnly: Bool { destinations.policy(for: app.packageName).destination == .phoneOnly }

    private var overrideLines: [String] {
        guard let key = target.key else { return [] }
        let value = store.customization(for: key, isCurrentProfile: app.sourceIsCurrentProfile)
        var lines: [String] = []
        if value.hideContent { lines.append(L10n.render("내용은 사용자 설정으로 숨겨요")) }
        if lines.isEmpty, value.displayName != nil || value.iconDigest != nil { lines.append(L10n.render("사용자 설정 적용")) }
        return lines
    }

    @ViewBuilder private var customization: some View {
        if let key = target.key {
            NotificationCustomizationEditor(
                store: store, key: key, appName: app.appName,
                profileName: target.profileName, isCurrentProfile: app.sourceIsCurrentProfile,
                canSave: { [root] in root.preferences.isAuthority && root.service.mainDeviceID == key.deviceID })
        }
    }

    var body: some View {
        if !target.showsAppChoices && !target.showsDestination {
            customization
        } else {
            VStack(spacing: 0) {
                Form {
                    Section {
                        HStack(spacing: RelayMetrics.Spacing.l) {
                            NotificationAppIcon(
                                source: app, collection: root.collections, edge: RelayMetrics.Size.avatar)
                            SettingsExplanation(title: app.appName, detail: target.profileName ?? "")
                            Button(L10n.render("사용자 설정")) { editing = true }
                                .buttonStyle(RelayActionButtonStyle()).disabled(target.key == nil)
                                .accessibilityLabel(L10n.render("\(app.appName) 사용자 설정"))
                        }
                        if target.showsAppChoices {
                            LabeledContent {
                                NotificationAppModePicker(
                                    collection: root.collections, packageName: app.packageName, appName: app.appName,
                                    phoneOnly: phoneOnly
                                ).labelsHidden().fixedSize().settingsPopUp()
                            } label: {
                                SettingsExplanation(
                                    title: L10n.render("이 앱 알림"),
                                    detail: phoneOnly ? L10n.render("폰에만 표시 중이라 Mac에 오지 않아요") : "")
                            }
                            LabeledContent(L10n.render("알림 미리보기")) {
                                NotificationPreviewPolicyPicker(
                                    collection: root.collections, packageName: app.packageName,
                                    appName: app.appName
                                ).labelsHidden().fixedSize().settingsPopUp()
                            }
                        }
                    } footer: {
                        ForEach(overrideLines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }
                    if target.showsDestination {
                        NotificationDestinationSection(model: destinations, app: app, device: target.device)
                    }
                }
                .formStyle(.grouped)
                HStack {
                    Spacer()
                    EscapeCloseButton { dismiss() }
                    Button(L10n.render("완료")) { dismiss() }.relayDefaultAction()
                        .buttonStyle(RelayActionButtonStyle(prominent: true))
                }.padding([.horizontal, .bottom], RelayMetrics.Spacing.xxl)
            }
            .frame(width: RelayMetrics.Size.settingsSheetMinWidth, height: RelayMetrics.Size.settingsSheetMinHeight)
            .sheet(isPresented: $editing) { customization }
        }
    }
}
