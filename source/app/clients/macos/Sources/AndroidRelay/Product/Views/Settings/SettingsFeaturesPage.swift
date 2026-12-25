import AndroidRelayCore
import SwiftUI

struct SettingsFeaturesPage: View {
    let root: ProductRoot
    @ObservedObject private var prefs: ProductPreferences

    init(root: ProductRoot) {
        self.root = root
        prefs = root.preferences
    }

    var body: some View {
        Form {
            SettingsPageTopSection()
            Section(L10n.render("기능")) {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
                    ForEach(ProductFeature.allCases, id: \.rawValue) { feature in
                        Toggle(
                            isOn: Binding(
                                get: { prefs.policy.permits(feature) }, set: { prefs.set(feature, enabled: $0) })
                        ) {
                            FeatureTitle(title: feature.title, beta: feature.isBeta)
                        }
                        .disabled(!prefs.canEdit)
                        .settingsSearchTarget("feature-" + feature.rawValue)
                    }
                    Text(L10n.render("두 기기에서 모두 켠 기능만 쓸 수 있어요. 폰에서 권한을 끄면 그 기능이 멈춰요."))
                        .font(.caption).foregroundStyle(.secondary)
                }.settingsSearchTarget("features")
            }
            BulkEnableSection(hub: root.uiControls)
            SettingsPhoneCallPermissions(root: root)
            MacFindSettings(root: root)
            MacMediaPermissionSection(enabled: prefs.isAuthority, controller: root.macControlServices.media)
                .settingsSearchTarget("mac-media-control")
            if prefs.policy.developer, MacNotificationViewing.offered {
                MacNotificationPermissionSection(
                    enabled: prefs.isAuthority, pairings: root.pairings,
                    controller: root.macControlServices.notifications.controller,
                    producer: root.localStatusNotifications,
                    operationalProducer: root.operationalStatusProducer,
                    bannerSource: root.macControlServices.notifications.bannerSource)
            }
            if !root.isPhone {
                PermissionRequestSettings(
                    inbox: root.macPermissionRequests, outgoing: root.phonePermissionRequests,
                    pairings: root.pairings, service: root.service, enabled: prefs.isAuthority)
            }
        }.formStyle(.grouped)
    }
}

struct FeatureTitle: View {
    let title: String
    let beta: Bool

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(title)
            if beta {
                Text(L10n.render("베타")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct SettingsFeatureOffNotice: View {
    @ObservedObject var prefs: ProductPreferences
    let feature: ProductFeature
    @Environment(\.settingsV4) private var v4

    var body: some View {
        if v4 {
            EmptyView()
        } else if prefs.policy.permits(feature) {
            Label(L10n.render("\(feature.title) 기능이 켜져 있어요"), systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        } else {
            SettingsAdaptiveRow {
                Text(L10n.render("\(feature.title) 기능이 꺼져 있어요")).foregroundStyle(.secondary)
            } trailing: {
                Button(SettingsFeatureLabel.turnOn) { SettingsNavigator.open(feature: feature) }
            }
        }
    }
}

enum SettingsFeatureLabel {
    static var turnOn: String { L10n.render("기능 켜기") }
}
