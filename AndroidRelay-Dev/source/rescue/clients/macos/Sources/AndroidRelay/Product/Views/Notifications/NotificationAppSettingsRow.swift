import AndroidRelayCore
import SwiftUI

struct NotificationAppSettingsRow: View {
    let root: ProductRoot
    let collection: ProductCollections
    let app: NotificationSource
    @ObservedObject private var store: NotificationCustomizationStore
    @ObservedObject private var destinations: NotificationPolicyModel
    @State private var sheet: SheetTarget?

    private struct SheetTarget: Identifiable {
        let id = UUID()
        let key: NotificationCustomizationKey
        let appName: String
        let profileName: String?
        let isCurrentProfile: Bool?
        let canSave: () -> Bool
    }

    init(root: ProductRoot, collection: ProductCollections, app: NotificationSource) {
        self.root = root
        self.collection = collection
        self.app = app
        _store = ObservedObject(wrappedValue: collection.notificationCustomizations)
        _destinations = ObservedObject(wrappedValue: root.uiControls.notifications)
    }

    private var isSeparateProfile: Bool {
        app.sourceIsCurrentProfile == false || (app.sourceProfileID != nil && app.sourceIsCurrentProfile != true)
    }

    private var key: NotificationCustomizationKey? {
        if let key = app.customizationKey { return key }
        return root.service.mainDeviceID.map {
            NotificationCustomizationKey(deviceID: $0, profileID: app.sourceProfileID, packageName: app.packageName)
        }
    }

    private var customization: NotificationCustomization? {
        key.map { store.customization(for: $0, isCurrentProfile: app.sourceIsCurrentProfile) }
    }
    private var phoneOnly: Bool { destinations.policy(for: app.packageName).destination == .phoneOnly }

    private var overrideLines: [String] {
        guard let value = customization else { return [] }
        var lines: [String] = []
        if let mode = value.deliveryMode { lines.append(L10n.render("알림 방식은 사용자 설정을 따라요: \(mode.title)")) }
        if value.hideContent { lines.append(L10n.render("내용은 사용자 설정으로 숨겨요")) }
        if lines.isEmpty, value.displayName != nil || value.iconDigest != nil { lines.append(L10n.render("사용자 설정 적용")) }
        return lines
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if !isSeparateProfile {
                    NotificationAppModePicker(
                        collection: collection, packageName: app.packageName, appName: app.appName,
                        phoneOnly: phoneOnly
                    )
                    .labelsHidden().fixedSize()
                    NotificationPreviewPolicyPicker(
                        collection: collection, packageName: app.packageName, appName: app.appName
                    )
                    .labelsHidden().fixedSize()
                }
                Button(L10n.render("사용자 설정")) { openSheet() }
                    .disabled(key == nil)
                    .accessibilityLabel(L10n.render("\(app.appName) 사용자 설정"))
            }
        } label: {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(app.appName)
                if isSeparateProfile {
                    Text(L10n.render("별도 프로필")).font(.caption).foregroundStyle(.secondary)
                }
                if phoneOnly {
                    Text(L10n.render("폰에만 표시 중이라 Mac에 오지 않아요")).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(overrideLines, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .sheet(item: $sheet) { target in
            NotificationCustomizationEditor(
                store: store, key: target.key, appName: target.appName,
                profileName: target.profileName, isCurrentProfile: target.isCurrentProfile, canSave: target.canSave)
        }
    }

    private func openSheet() {
        guard let key else { return }
        let deviceID = key.deviceID
        sheet = SheetTarget(
            key: key, appName: app.appName,
            profileName: isSeparateProfile ? L10n.render("별도 프로필") : nil, isCurrentProfile: app.sourceIsCurrentProfile,
            canSave: { [root] in root.preferences.isAuthority && root.service.mainDeviceID == deviceID })
    }
}
