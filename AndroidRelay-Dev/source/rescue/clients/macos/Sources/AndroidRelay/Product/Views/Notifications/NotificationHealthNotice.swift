import AndroidRelayCore
import AppKit
import SwiftUI

enum NotificationHealthIssue: Equatable {
    case phoneAccessDenied, phoneRecovering, phoneDisconnected, phoneReadFailed
    case macNotificationsOff, macDeliveryFailed, macPermissionNotAsked
    case showingLastKnown
    case refreshingLastKnown
    case buttonsBusy
    case codesHidden, codesRemembered

    static func current(
        listener: NotificationListenerState?, mac: RelayUserNotifications.AuthorizationState,
        stale: Bool, hasRows: Bool,
        buttons: RelayUserNotifications.ButtonAcceptanceIssue? = nil,
        codes: SensitiveCodesAccess.State? = nil
    ) -> [NotificationHealthIssue] {
        var issues: [NotificationHealthIssue] = []
        switch listener {
        case .accessDenied: issues.append(.phoneAccessDenied)
        case .recovering: issues.append(.phoneRecovering)
        case .disconnected: issues.append(.phoneDisconnected)
        case .readFailed: issues.append(.phoneReadFailed)
        case .connected, .disabled, nil: break
        }
        if stale, hasRows, !issues.contains(.phoneReadFailed) {
            issues.append(listener == .connected ? .refreshingLastKnown : .showingLastKnown)
        }
        switch mac {
        case .denied, .alertsDisabled: issues.append(.macNotificationsOff)
        case .deliveryFailed: issues.append(.macDeliveryFailed)
        case .notDetermined: issues.append(.macPermissionNotAsked)
        case .enabled, .unknown: break
        }
        if buttons == .busy { issues.append(.buttonsBusy) }
        switch codes {
        case .remembered: issues.append(.codesRemembered)
        case .notAllowed, .unknown: issues.append(.codesHidden)
        case .allowed, .notNeeded, nil: break
        }
        return issues
    }

    var message: String {
        switch self {
        case .phoneAccessDenied: L10n.render("폰에서 \(ProductName.app)의 알림 접근 권한을 허용해 주세요.")
        case .phoneRecovering: L10n.render("폰의 알림 연결을 복구하고 있어요.")
        case .phoneDisconnected: L10n.render("폰의 알림 연결이 끊겼어요. 다시 연결을 시도하고 있어요.")
        case .phoneReadFailed: L10n.render("폰에서 알림을 확인하지 못했어요.")
        case .macNotificationsOff: L10n.render("Mac 알림이 꺼져 있어 새 알림 배너가 뜨지 않아요.")
        case .macDeliveryFailed: L10n.render("Mac에 알림 배너를 띄우지 못했어요.")
        case .macPermissionNotAsked: L10n.render("새 알림을 Mac 배너로 받으려면 알림을 허용해 주세요.")
        case .showingLastKnown: L10n.render("다시 연결하는 중이에요. 마지막으로 받은 알림을 보여 주고 있어요.")
        case .refreshingLastKnown: L10n.render("새 알림을 불러오는 중이에요. 그동안 마지막으로 받은 알림을 보여 줘요.")
        case .buttonsBusy: L10n.render("처리 중인 알림 버튼이 많아 방금 누른 버튼은 받지 못했어요. 잠시 뒤 다시 눌러 주세요.")
        case .codesHidden: L10n.render("Android가 인증번호 알림 내용을 가렸어요.")
        case .codesRemembered: L10n.render("폰이 USB나 같은 Wi-Fi로 연결되면 허용해요.")
        }
    }

    var symbol: String {
        switch self {
        case .phoneAccessDenied, .macNotificationsOff, .macDeliveryFailed, .macPermissionNotAsked: "bell.slash"
        case .phoneRecovering, .phoneDisconnected, .showingLastKnown, .refreshingLastKnown:
            "arrow.triangle.2.circlepath"
        case .phoneReadFailed: "exclamationmark.circle"
        case .buttonsBusy: "hourglass"
        case .codesHidden, .codesRemembered: "eye.slash"
        }
    }
}

enum NotificationClearSummary {
    static func text(_ results: [ProductCollections.NotificationClearResult]) -> String? {
        guard !results.isEmpty else { return nil }
        let removed = results.filter { $0.outcome == .dismissed || $0.outcome == .already_absent }.count
        let changed = results.filter { $0.outcome == .stale }.count
        let kept = results.filter { $0.outcome == .not_clearable }.count
        let failed = results.filter { $0.outcome == .failed || $0.outcome == .permission }.count
        var parts: [String] = []
        if removed > 0 { parts.append(L10n.render("\(removed)개 지움")) }
        if failed > 0 { parts.append(L10n.render("\(failed)개 실패")) }
        if changed > 0 { parts.append(L10n.render("\(changed)개 변경됨")) }
        if kept > 0 { parts.append(L10n.render("\(kept)개 삭제 불가")) }
        return parts.joined(separator: ", ")
    }
}

struct NotificationHealthNotice: View {
    @ObservedObject var collection: ProductCollections
    let hasRows: Bool
    @ObservedObject var center: RelayUserNotifications
    @ObservedObject var codes: SensitiveCodesAccess
    let authority: Bool
    let liveRows: [AndroidNotificationSnapshot]

    var body: some View {
        let issues = NotificationHealthIssue.current(
            listener: collection.notificationListenerHealth,
            mac: collection.macNotificationHealth, stale: collection.notificationsAreStale, hasRows: hasRows,
            buttons: center.buttonAcceptanceIssue,
            codes: SensitiveCodesAccess.notice(authority: authority, rows: liveRows, state: codes.state))
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) {
                ForEach(issues, id: \.self) { issue in
                    HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                        Image(systemName: issue.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(issue.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: RelayMetrics.Spacing.m)
                        action(issue)
                    }
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.top, RelayMetrics.Spacing.s).padding(
                .bottom, RelayMetrics.Spacing.m)
        }
    }

    @ViewBuilder private func action(_ issue: NotificationHealthIssue) -> some View {
        switch issue {
        case .phoneReadFailed:
            Button(L10n.render("다시 시도")) { Task { await collection.refreshNotifications() } }
                .disabled(collection.refreshingNotifications).fixedSize()
        case .macNotificationsOff, .macDeliveryFailed:
            Button(L10n.render("시스템 설정 열기")) {
                let id = Bundle.main.bundleIdentifier ?? RelayIdentity.current.scoped("local.androidrelay.app")
                if let url = URL(
                    string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")
                {
                    NSWorkspace.shared.open(url)
                }
            }.fixedSize()
        case .macPermissionNotAsked:
            Button(L10n.render("알림 허용")) { Task { _ = await center.requestAuthorization() } }
                .fixedSize()
        case .codesHidden:
            if codes.isWorking {
                ProgressView().controlSize(.small)
            } else {
                Button(L10n.render("허용")) { Task { await codes.allow() } }
                    .help(L10n.render("Android가 가린 인증번호를 \(ProductName.app)이 받게 해요.")).fixedSize()
            }
        case .phoneAccessDenied, .phoneRecovering, .phoneDisconnected, .showingLastKnown, .refreshingLastKnown,
            .buttonsBusy,
            .codesRemembered:
            EmptyView()
        }
    }
}
