import AndroidRelayCore
import SwiftUI

struct NotificationDestinationSection: View {
    @ObservedObject private var model: NotificationPolicyModel
    let apps: [NotificationSource]
    let discovered: [String]

    init(hub: RelayUIControlsHub, apps: [NotificationSource], discovered: [String]) {
        model = hub.notifications
        self.apps = apps
        self.discovered = discovered
    }

    var body: some View {
        Section(L10n.render("알림을 보여 줄 곳")) {
            let profiles = NotificationAppProfile.profiles(discovered: discovered)
            if !profiles.isEmpty {
                Text(L10n.render("폰에서 찾은 앱: 메신저와 메일 앱은 아래 목록에서 따로 정할 수 있어요."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(NotificationPackageRows.packageWide(apps)) { app in row(app) }
            Text(L10n.render("Mac에서 직접 오는 다른 앱 알림은 \(ProductName.app)이 막거나 읽음 처리할 수 없어요. macOS 알림 설정에서 따로 정해 주세요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.settingsSearchTarget("notifications-destination")
    }

    private func row(_ app: NotificationSource) -> some View {
        let package = app.packageName
        let policy = model.policy(for: package)
        return VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            LabeledContent {
                HStack(spacing: RelayMetrics.Spacing.m) {
                    Picker(
                        app.appName,
                        selection: Binding(
                            get: { policy.destination },
                            set: { value in Task { await model.setDestination(value, for: package) } })
                    ) {
                        ForEach(NotificationDestinationSection.choices(current: policy.destination), id: \.self) {
                            Text(RelayControlPresentation.title($0)).tag($0).disabled(
                                !NotificationDestinationSection.isSelectable($0))
                        }
                    }.labelsHidden().fixedSize()
                    Button(L10n.render("연동 끄기")) { Task { await model.disableIntegration(for: package) } }
                        .disabled(!policy.isIntegrated)
                        .accessibilityLabel(L10n.render("\(app.appName) 알림 연동 끄기"))
                }
            } label: {
                Text(app.appName)
            }
            if !NotificationDestinationSection.isSelectable(policy.destination) {
                Text(L10n.render("'연결된 동안 Mac에서만'은 지원하지 않아요. 다른 방식을 골라 주세요."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            autoRead(app: app, policy: policy)
            if let status = status(package) { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .contain)
        .task(id: package) { await model.refreshCapability(for: package) }
    }

    @ViewBuilder private func autoRead(app: NotificationSource, policy: NotificationAppPolicy) -> some View {
        if NotificationDestinationSection.removesOriginal(policy.destination) {
            Text(L10n.render("Mac에서만 받으면 폰의 원본이 없어서 자동 읽음 처리를 지원하지 않아요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            autoReadControl(app: app, policy: policy)
        }
    }
    static func isSelectable(_ destination: NotificationDestination) -> Bool {
        destination != .macOnlyWhileConnected
    }
    static func choices(current: NotificationDestination) -> [NotificationDestination] {
        NotificationDestination.allCases.filter { isSelectable($0) || $0 == current }
    }
    static func removesOriginal(_ destination: NotificationDestination) -> Bool {
        destination == .macOnly || destination == .macOnlyWhileConnected
    }
    @ViewBuilder private func autoReadControl(app: NotificationSource, policy: NotificationAppPolicy) -> some View {
        switch AutoReadPresentation(capability: model.readCapability(for: app.packageName), policy: policy) {
        case .available(let isOn):
            Toggle(
                L10n.render("알림을 자동으로 읽음 처리"),
                isOn: Binding(
                    get: { isOn },
                    set: { value in Task { await model.setAutoRead(value, for: app.packageName) } })
            ).settingsSwitch()
                .help(L10n.render("이 앱이 읽음 처리를 지원할 때만 켤 수 있어요. 기본은 꺼져 있어요."))
        case .dismissOnly:
            Text(L10n.render("이 앱은 알림 지우기만 가능해서 자동 읽음 처리를 지원하지 않아요. 지우기는 읽음 처리와 달라요."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .unsupported:
            Text(L10n.render("자동 읽음 처리를 지원하지 않아요.")).font(.caption).foregroundStyle(.secondary)
        case .checking:
            Text(L10n.render("읽음 처리 지원 여부를 확인하고 있어요.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func status(_ package: String) -> String? {
        switch model.enforcement[package] {
        case nil: nil
        case .waitingForBackend?: L10n.render("선택은 저장했어요. 알림 정책을 적용하는 기능이 연결되면 적용돼요.")
        case .applied?: nil
        case .pending?: L10n.render("적용을 기다리는 중이에요.")
        case .blocked(let reason)?: L10n.render("적용하지 못했어요") + ", " + reason
        }
    }
}

enum NotificationPackageRows {
    static func packageWide(_ sources: [NotificationSource]) -> [NotificationSource] {
        var chosen: [String: NotificationSource] = [:]
        var order: [String] = []
        for source in sources {
            guard let current = chosen[source.packageName] else {
                chosen[source.packageName] = source
                order.append(source.packageName)
                continue
            }
            if current.sourceIsCurrentProfile == false, source.sourceIsCurrentProfile != false {
                chosen[source.packageName] = source
            }
        }
        return order.compactMap { chosen[$0] }
    }
}
