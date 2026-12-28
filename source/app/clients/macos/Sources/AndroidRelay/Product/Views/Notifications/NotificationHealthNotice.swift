import AndroidRelayCore
import AppKit
import SwiftUI

enum NotificationRefreshState: Equatable {
    case idle, loading, failed

    init(available: Bool, refreshing: Bool, failed: Bool) {
        if !available { self = .idle } else if refreshing { self = .loading } else { self = failed ? .failed : .idle }
    }

    var pageProblem: ShellPageProblem? { self == .idle ? nil : .notificationRefresh }

    func showsRetryBelowList(empty: Bool, searching: Bool) -> Bool {
        self == .failed && (!empty || searching)
    }
}

enum NotificationHealthIssue: Hashable {
    case phoneAccessDenied, phoneRecovering, phoneDisconnected, phoneReadFailed
    case macNotificationsOff, macDeliveryFailed, macPermissionNotAsked
    case showingLastKnown
    case receivedUntil(Date?)
    case keepingLastKnown(String)
    case refreshingLastKnown
    case buttonsBusy
    case codesHidden, codesHiddenWithoutCopy, codesRemembered

    static func away(_ state: V4DeviceCard.State, lastReceived: Date? = nil) -> Self {
        if let line = V4DeviceCard.stopMessage(state, hasItems: true) { return .keepingLastKnown(line) }
        if case .searching(_, _?) = state { return .receivedUntil(lastReceived) }
        return .showingLastKnown
    }

    static func interruption(_ listener: NotificationListenerState?) -> Self? {
        switch listener {
        case .recovering: .phoneRecovering
        case .disconnected: .phoneDisconnected
        case .readFailed: .phoneReadFailed
        case .connected, .disabled, .accessDenied, nil: nil
        }
    }

    static func current(
        listener: NotificationListenerState?, mac: RelayUserNotifications.AuthorizationState,
        stale: Bool, hasRows: Bool, away: V4DeviceCard.State? = nil, lastReceived: Date? = nil,
        refresh: NotificationRefreshState = .idle,
        buttons: RelayUserNotifications.ButtonAcceptanceIssue? = nil,
        codes: SensitiveCodesAccess.State? = nil, codesCopy: Bool = true,
        closed: RelayUserNotifications.AuthorizationState? = nil
    ) -> [NotificationHealthIssue] {
        var issues: [NotificationHealthIssue] = []
        if let away {
            if hasRows { issues.append(Self.away(away, lastReceived: lastReceived)) }
        } else if listener == .accessDenied {
            issues.append(.phoneAccessDenied)
        } else if refresh == .loading {
            if stale && hasRows { issues.append(.refreshingLastKnown) }
        } else if refresh == .idle {
            if let interruption = interruption(listener) { issues.append(interruption) }
            if stale, hasRows, issues.isEmpty {
                issues.append(listener == .connected ? .refreshingLastKnown : .showingLastKnown)
            }
        }
        switch mac {
        case .denied, .alertsDisabled: if closed != mac { issues.append(.macNotificationsOff) }
        case .deliveryFailed: issues.append(.macDeliveryFailed)
        case .notDetermined: issues.append(.macPermissionNotAsked)
        case .enabled, .unknown: break
        }
        if buttons == .busy { issues.append(.buttonsBusy) }
        switch codes {
        case .remembered: issues.append(.codesRemembered)
        case .notAllowed, .unknown: issues.append(codesCopy ? .codesHidden : .codesHiddenWithoutCopy)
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
        case .receivedUntil(let time?): L10n.render("폰과 연결되지 않았어요. \(PhoneGap.moment(time))까지 받은 알림이에요.")
        case .receivedUntil(nil): L10n.render("폰과 연결되지 않았어요. 마지막으로 받은 알림이에요.")
        case .keepingLastKnown(let line): line
        case .refreshingLastKnown: L10n.render("새 알림을 불러오는 중이에요. 그동안 마지막으로 받은 알림을 보여 줘요.")
        case .buttonsBusy: L10n.render("처리 중인 알림 버튼이 많아 방금 누른 버튼은 받지 못했어요. 잠시 뒤 다시 눌러 주세요.")
        case .codesHidden: L10n.render("Android가 인증번호를 가리고 있어요. 허용하면 내용이 보이고 바로 복사돼요.")
        case .codesHiddenWithoutCopy: L10n.render("Android가 인증번호를 가리고 있어요. 허용하면 내용이 보여요.")
        case .codesRemembered: L10n.render("폰을 USB로 연결하거나, 같은 Wi-Fi에서 폰의 무선 디버깅을 켜면 허용해요.")
        }
    }

    var passes: Bool {
        switch self {
        case .phoneRecovering, .phoneDisconnected, .phoneReadFailed, .showingLastKnown, .receivedUntil,
            .keepingLastKnown, .refreshingLastKnown, .buttonsBusy:
            true
        case .phoneAccessDenied, .macNotificationsOff, .macDeliveryFailed, .macPermissionNotAsked, .codesHidden,
            .codesHiddenWithoutCopy,
            .codesRemembered:
            false
        }
    }

    var symbol: String {
        switch self {
        case .phoneAccessDenied, .macNotificationsOff, .macDeliveryFailed, .macPermissionNotAsked: "bell.slash"
        case .phoneRecovering, .phoneDisconnected, .showingLastKnown, .refreshingLastKnown:
            "arrow.triangle.2.circlepath"
        case .phoneReadFailed: "exclamationmark.circle"
        case .receivedUntil, .keepingLastKnown: "iphone.slash"
        case .buttonsBusy: "hourglass"
        case .codesHidden, .codesHiddenWithoutCopy, .codesRemembered: "lock"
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
        let unknown = results.filter { $0.outcome == nil }.count
        var parts: [String] = []
        if removed > 0 { parts.append(L10n.render("\(removed)개 지움")) }
        if failed > 0 { parts.append(L10n.render("\(failed)개 실패")) }
        if changed > 0 { parts.append(L10n.render("\(changed)개 변경됨")) }
        if kept > 0 { parts.append(L10n.render("\(kept)개 삭제 불가")) }
        if unknown > 0 { parts.append(L10n.render("\(unknown)개 확인 안 됨")) }
        return parts.joined(separator: ", ")
    }
}

struct NotificationHealthNotice: View {
    @ObservedObject var collection: ProductCollections
    let hasRows: Bool
    let refresh: NotificationRefreshState
    @ObservedObject var center: RelayUserNotifications
    @ObservedObject var codes: SensitiveCodesAccess
    @ObservedObject var copier: VerificationCodeCopier
    let passing: Bool
    var away: V4DeviceCard.State?
    var connect: PhoneConnectButton?

    var body: some View {
        let issues = NotificationHealthIssue.current(
            listener: collection.notificationListenerHealth,
            mac: collection.macNotificationHealth, stale: collection.notificationsAreStale, hasRows: hasRows,
            away: away,
            lastReceived: collection.lastNotificationReceipt, refresh: refresh,
            buttons: center.buttonAcceptanceIssue,
            codes: codes.noticeState, codesCopy: copier.enabled, closed: center.offNoticeClosed
        ).filter { $0.passes == passing }
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                ForEach(issues, id: \.self) { issue in
                    HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                        Image(systemName: issue.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(issue.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: RelayMetrics.Spacing.m)
                        action(issue)
                    }
                    if issue == .codesHidden || issue == .codesHiddenWithoutCopy, let error = codes.error {
                        Text(error.localizedDescription).font(.caption).foregroundStyle(RelayStatusColor.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.top, RelayMetrics.Spacing.m).padding(
                .bottom, RelayMetrics.Spacing.m)
        }
    }

    static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? RelayIdentity.current.scoped("local.androidrelay.app")
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func closeButton(_ close: @escaping () -> Void) -> some View {
        Button(action: close) { Image(systemName: "xmark") }
            .buttonStyle(RelayActionButtonStyle(iconOnly: true))
            .help(L10n.render("닫기"))
            .accessibilityLabel(L10n.render("닫기"))
    }

    @ViewBuilder private func action(_ issue: NotificationHealthIssue) -> some View {
        switch issue {
        case .phoneReadFailed:
            Button(L10n.render("다시 시도")) { Task { await collection.refreshNotifications() } }
                .disabled(collection.refreshingNotifications).fixedSize()
        case .macNotificationsOff:
            HStack(spacing: RelayMetrics.Spacing.xs) {
                Button(L10n.render("시스템 설정 열기")) { Self.openSystemSettings() }
                closeButton { center.closeOffNotice() }
            }.fixedSize()
        case .macDeliveryFailed:
            Button(L10n.render("시스템 설정 열기")) { Self.openSystemSettings() }.fixedSize()
        case .macPermissionNotAsked:
            Button(L10n.render("알림 허용")) { Task { _ = await center.requestAuthorization() } }
                .fixedSize()
        case .codesHidden, .codesHiddenWithoutCopy:
            HStack(spacing: RelayMetrics.Spacing.xs) {
                if codes.isWorking {
                    ProgressView().controlSize(.small)
                } else {
                    Button(L10n.render("허용")) { Task { await codes.allow() } }
                        .help(L10n.render("Android가 가린 인증번호를 \(ProductName.app)이 받게 해요.")).fixedSize()
                }
                closeButton { codes.closeNotice() }
            }.fixedSize()
        case .showingLastKnown, .receivedUntil, .keepingLastKnown:
            if let connect { connect.buttonStyle(RelayActionButtonStyle()).fixedSize() }
        case .codesRemembered:
            if codes.isWorking {
                ProgressView().controlSize(.small)
            } else {
                closeButton { codes.cancelRemembered() }.fixedSize()
            }
        case .phoneAccessDenied, .phoneRecovering, .phoneDisconnected, .refreshingLastKnown, .buttonsBusy:
            EmptyView()
        }
    }
}
