import AndroidRelayCore
import AppKit
import SwiftUI

enum ShellPageProblem: PreferenceKey, Equatable {
    case connection, notificationRefresh

    static let defaultValue: Self? = nil
    static func reduce(value: inout Self?, nextValue: () -> Self?) {
        value = nextValue() ?? value
    }
}

enum ShellProblem: Equatable {
    case savedDevices, permission, connection, screen, operation, pairingMissing, securityMismatch
    case wake(ScreenOperationFailure)
    case updatePhone(internetLegacy: Bool)
    var message: String {
        switch self {
        case .updatePhone: L10n.render("폰 앱을 업데이트해 주세요")
        case .savedDevices: L10n.render("저장된 폰을 불러오지 못했어요.")
        case .pairingMissing: ConnectionEngineError.pairingMissing.localizedDescription
        case .securityMismatch: PhoneGap.securityMismatch.title
        case .permission: L10n.render("폰 화면을 보려면 권한을 확인해 주세요.")
        case .connection: L10n.render("폰과 연결하지 못했어요.")
        case .screen: L10n.render("폰 화면을 받지 못했어요. 연결을 다시 확인해 주세요.")
        case .operation: L10n.render("요청을 완료하지 못했어요. 연결을 다시 확인해 주세요.")
        case .wake(let failure): PhoneWakePresentation.text(.failed(failure))
        }
    }
    var detail: String? {
        if case .wake(let failure) = self { return PhoneWakePresentation.failureDetail(.failed(failure)) }
        if self == .pairingMissing || self == .securityMismatch { return PhoneGap.securityMismatch.advice }
        if case .updatePhone(let internetLegacy) = self {
            return internetLegacy
                ? L10n.render("현재 인터넷 연결은 이전 프로토콜을 써요. USB나 같은 Wi-Fi로 연결하면 업데이트할 수 있어요.")
                : L10n.render("보안 로컬 연결을 쓰려면 업데이트가 필요해요. USB나 같은 Wi-Fi로 연결하면 업데이트할 수 있어요.")
        }
        return nil
    }
    var settingsDestination: SettingsDestination? {
        switch self {
        case .savedDevices: .connection
        case .permission: .screen
        case .updatePhone: .updates
        case .connection, .screen, .operation, .wake, .pairingMissing, .securityMismatch: nil
        }
    }
    var opensSettings: Bool { settingsDestination != nil }
    var mayPass: Bool { self == .connection || self == .screen }

    enum Recovery: Equatable {
        case settings(SettingsDestination), reconnect, recoverScreen, retryWake, acknowledge, pair
    }
    func recovery(connected: Bool) -> Recovery {
        if let settingsDestination { return .settings(settingsDestination) }
        switch self {
        case .wake: return .retryWake
        case .pairingMissing, .securityMismatch: return .pair
        case .screen: return connected ? .recoverScreen : .reconnect
        case .operation: return connected ? .acknowledge : .reconnect
        case .connection, .savedDevices, .permission, .updatePhone: return .reconnect
        }
    }
    func actionTitle(connected: Bool) -> String {
        switch recovery(connected: connected) {
        case .settings: L10n.render("설정 열기")
        case .retryWake: L10n.render("다시 시도")
        case .pair: L10n.render("다시 페어링")
        case .recoverScreen: L10n.render("화면 다시 열기")
        case .acknowledge: L10n.render("확인")
        case .reconnect: L10n.render("다시 연결")
        }
    }
    var actionTitle: String { actionTitle(connected: false) }
    static func select(
        savedDevices: Bool, permission: Bool, connected: Bool,
        connectionError: Bool, screenError: Bool, operationError: Bool, wakeFailure: ScreenOperationFailure? = nil,
        localUpdateRequired: Bool = false, pairingMissing: Bool = false, securityMismatch: Bool = false,
        internetUpdateRequired: Bool = false,
        page: ShellPageProblem? = nil, problemAction: String? = nil
    ) -> Self? {
        if savedDevices { return .savedDevices }
        if permission { return .permission }
        if localUpdateRequired && !connected { return .updatePhone(internetLegacy: false) }
        if pairingMissing && !connected { return .pairingMissing }
        if securityMismatch && !connected { return .securityMismatch }
        if internetUpdateRequired { return .updatePhone(internetLegacy: true) }
        let pageExplains =
            connected
            ? page == .notificationRefresh && (problemAction == nil || problemAction == "notifications")
            : page == .connection
        if connectionError && !connected && !pageExplains { return .connection }
        if screenError { return .screen }
        if let wakeFailure, wakeFailure != .cancelled { return .wake(wakeFailure) }
        if (connectionError && !pageExplains) || operationError { return .operation }
        return nil
    }
}

struct ShellProblemBanner: View {
    let root: ProductRoot
    let page: ShellPageProblem?
    @ObservedObject private var service: ProductService
    @ObservedObject private var mobile: MobileDataController
    @ObservedObject private var activity: ActivityCenter
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var protection: ScreenProtectionController
    init(root: ProductRoot, page: ShellPageProblem? = nil) {
        self.page = page
        self.root = root
        service = root.service
        mobile = root.mobileData
        activity = root.activity
        pairings = root.pairings
        protection = root.mirror.protection
    }
    private var mobileFailed: Bool { if case .failed = mobile.state { true } else { false } }
    private var screenPath: ScreenPathNotice? {
        guard service.activeTransport == .mobileData else { return nil }
        return ScreenPathNotice.resolve(
            mobile.screenPathState, failure: mobile.screenPathFailure,
            directStopped: mobile.offersRelayAlternative, relayConnected: mobile.state.isConnected)
    }
    private var wakeFailure: ScreenOperationFailure? {
        if case .failed(let failure) = activity.phoneWakeOutcome { return failure }
        return nil
    }
    var body: some View {
        let path = screenPath
        if let path {
            ScreenPathRow(notice: path, useRelay: { root.useRelayForScreen() }, retry: { root.retryScreenPath() })
        }
        let problem = ShellProblem.select(
            savedDevices: pairings.problem != nil,
            permission: protection.needsMacPermission, connected: service.isConnected,
            connectionError: service.problem != nil
                || (mobileFailed && !service.isConnected && service.activeTransport == .mobileData),
            screenError: service.activeTransport == .mobileData && mobile.screenProblem != nil
                && (path == nil || path?.suggestion == true),
            operationError: activity.errorMessage != nil,
            wakeFailure: wakeFailure, localUpdateRequired: service.connectionIssue == .phoneUpdateRequired,
            pairingMissing: service.connectionIssue == .pairingMissing,
            securityMismatch: service.gap == .securityMismatch,
            internetUpdateRequired: mobile.phoneUpdateRequired, page: page, problemAction: service.problemAction)
        if let problem, !problem.mayPass { row(problem) }
        LastingNotice(problem?.mayPass == true) { if let problem { row(problem) } }
    }

    private func row(_ problem: ShellProblem) -> some View {
        ShellProblemRow(
            problem: problem, connected: service.isConnected,
            perform: { recovery in
                switch recovery {
                case .settings(let destination): SettingsNavigator.open(destination)
                case .retryWake: Task { await root.wakePhoneScreen() }
                case .pair: ShellNavigation.shared.connectPhone()
                case .recoverScreen:
                    if root.mirror.canRetryCapture { root.mirror.retryCapture() } else { root.repairScreenRequest() }
                case .acknowledge:
                    activity.acknowledgeError()
                    if problem == .operation { service.acknowledgeProblem() }
                case .reconnect:
                    Task {
                        await service.reconnect()
                        if service.isConnected { activity.update(L10n.render("연결됨")) }
                        if problem == .screen && root.mirror.canRetryCapture { root.mirror.retryCapture() }
                    }
                }
            },
            details: { SettingsNavigator.open(problem == .savedDevices ? .connection : .help) }, root: root)
    }
}

struct ScreenPathRow: View {
    let notice: ScreenPathNotice
    let useRelay: () -> Void
    let retry: () -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                message
                Spacer(minLength: RelayMetrics.Spacing.m)
                actions
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                message
                HStack {
                    Spacer(minLength: 0)
                    actions
                }
            }
        }
        .padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.l).background(
            .regularMaterial)
    }
    private var message: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.m) {
            if notice.suggestion {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(notice.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                if !notice.detail.isEmpty {
                    Text(notice.detail).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
        }
    }
    private var actions: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            if notice.offersRelay {
                Button(L10n.render("중계 연결 사용"), action: useRelay).buttonStyle(RelayActionButtonStyle())
            }
            if !notice.suggestion { Button(L10n.render("다시 시도"), action: retry).buttonStyle(RelayActionButtonStyle()) }
        }
        .fixedSize()
    }
}

struct ShellProblemRow: View {
    let problem: ShellProblem
    let connected: Bool
    let perform: (ShellProblem.Recovery) -> Void
    let details: () -> Void
    var root: ProductRoot? = nil
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                message
                Spacer(minLength: RelayMetrics.Spacing.m)
                actions
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                message
                HStack {
                    Spacer(minLength: 0)
                    actions
                }
            }
        }
        .padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.l).background(
            .regularMaterial)
    }
    private var message: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.m) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(problem.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let detail = problem.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
    private var actions: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            if let root { HelperWhyButton(root: root, problem: problem.message) }
            Button(L10n.render("자세히"), action: details).buttonStyle(RelayActionButtonStyle()).help(
                L10n.render("문제 해결에서 진단 보기"))
            if case .wake = problem {
                Button(L10n.render("닫기")) { perform(.acknowledge) }.buttonStyle(RelayActionButtonStyle())
            }
            Button(problem.actionTitle(connected: connected)) {
                perform(problem.recovery(connected: connected))
            }.buttonStyle(RelayActionButtonStyle())
        }
        .fixedSize()
    }
}

struct ShellOnboarding: View {
    var body: some View {
        ContentUnavailableView {
            Label(L10n.render("폰을 연결해 주세요"), systemImage: "iphone.radiowaves.left.and.right")
        } description: {
            Text(L10n.render("폰의 문자, 사진, 앱을 이 Mac에서 써 보세요."))
        } actions: {
            Button(L10n.render("시작하기")) { ShellNavigation.shared.connectPhone() }.buttonStyle(
                RelayActionButtonStyle(prominent: true))
            Button(L10n.render("이미 연결한 적 있어요")) { ShellNavigation.shared.connectPhone(previouslyConnected: true) }
                .buttonStyle(RelayActionButtonStyle())
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
