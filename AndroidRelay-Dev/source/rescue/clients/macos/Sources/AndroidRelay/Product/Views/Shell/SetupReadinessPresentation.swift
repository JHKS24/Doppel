import AndroidRelayCore
import SwiftUI

enum SetupReadinessPresentation {
    struct Line: Equatable {
        let text: String
        let inProgress: Bool
        let failed: Bool
    }

    static func line(_ state: SetupReadiness.State) -> Line? {
        switch state {
        case .idle: nil
        case .registered: Line(text: L10n.render("등록되었어요. 폰의 응답을 기다리는 중이에요."), inProgress: true, failed: false)
        case .connecting: Line(text: L10n.render("폰 응답 확인 중"), inProgress: true, failed: false)
        case .ready: Line(text: L10n.render("연결됨"), inProgress: false, failed: false)
        case .waiting(.timedOut):
            Line(
                text: L10n.render("폰이 응답하지 않았어요. 폰에서 \(ProductName.app)을 연 채로 다시 시도해 주세요."),
                inProgress: false, failed: true)
        case .waiting(.changedDevice):
            Line(text: L10n.render("다른 폰이 선택되어 확인을 멈췄어요."), inProgress: false, failed: true)
        case .waiting(.cancelled): Line(text: L10n.render("연결 확인을 멈췄어요."), inProgress: false, failed: true)
        }
    }

    static func replacesSetupMessage(_ state: SetupReadiness.State) -> Bool {
        switch state {
        case .registered, .connecting, .waiting: true
        case .idle, .ready: false
        }
    }

    struct Permission: Equatable, Identifiable {
        let id: String
        let title: String
        let granted: Bool?
    }

    static func permissions(_ status: ProductStatus?) -> [Permission] {
        [
            Permission(id: "notifications", title: L10n.render("알림"), granted: status?.notificationAccessGranted),
            Permission(id: "messages", title: L10n.render("문자"), granted: status?.accessGranted(.messages)),
            Permission(id: "dial", title: L10n.render("전화 걸기|permission"), granted: status?.dialAccessGranted),
            Permission(id: "contacts", title: L10n.render("연락처"), granted: status?.contactsReady),
        ]
    }

    static func live(_ current: ProductStatus?, connected: Bool, verified: ProductStatus?) -> ProductStatus? {
        connected && current?.deviceID == verified?.deviceID ? current : nil
    }

    static func permissionState(_ granted: Bool?, connected: Bool) -> RelayFeatureState {
        SettingsPhonePermissionState(connected: connected, available: granted).featureState
    }
}

struct SetupReadinessStatus: View {
    @ObservedObject var readiness: SetupReadiness

    var body: some View {
        if let line = SetupReadinessPresentation.line(readiness.state), readiness.state != .ready {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                if line.inProgress {
                    ProgressView().controlSize(.small)
                } else if line.failed {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Text(line.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct SetupStepMessage: View {
    @ObservedObject var readiness: SetupReadiness
    let busy: Bool
    let message: String

    var body: some View {
        if !SetupReadinessPresentation.replacesSetupMessage(readiness.state) {
            if busy {
                ProgressView(message).controlSize(.small)
            } else if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

struct LiveSetupPermissionList: View {
    @ObservedObject var readiness: SetupReadiness
    @ObservedObject var service: ProductService
    var body: some View {
        SetupPermissionList(
            status: SetupReadinessPresentation.live(
                service.readinessStatus, connected: service.isConnected,
                verified: readiness.permissions))
    }
}

struct SetupPermissionList: View {
    let status: ProductStatus?

    var body: some View {
        ForEach(SetupReadinessPresentation.permissions(status)) { item in
            HStack {
                Text(item.title)
                Spacer()
                RelayStateLabel(
                    state: SetupReadinessPresentation.permissionState(item.granted, connected: status != nil))
            }.accessibilityElement(children: .combine)
        }
    }
}

struct SetupReadinessRetry: View {
    @ObservedObject var readiness: SetupReadiness
    let started: Bool
    let busy: Bool
    let retry: () -> Void

    var body: some View {
        if started, case .waiting(let failure) = readiness.state, failure != .changedDevice {
            Button(L10n.render("다시 확인"), action: retry).disabled(busy)
        }
    }
}
