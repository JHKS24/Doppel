import AndroidRelayCore
import SwiftUI

struct StartupNotice: Equatable {
    let unexpectedExit: Bool
    let relaunchStopped: Bool
    let failure: AppLifecycleJournal.StartupFailure?
    let storageFailed: Bool

    static func current(state: AppLifecycleJournal.State, storageFailed: Bool) -> Self? {
        let notice = Self(
            unexpectedExit: state.unexpectedExit,
            relaunchStopped: state.automaticRelaunch && state.relaunchStopped,
            failure: state.startupFailure, storageFailed: storageFailed)
        return notice.unexpectedExit || notice.failure != nil || notice.storageFailed ? notice : nil
    }

    var title: String {
        if failure != nil { return L10n.render("시작 중 문제가 발생했어요.") }
        if unexpectedExit { return L10n.render("이전 실행이 정상적으로 종료되지 않았어요.") }
        return L10n.render("시작 상태를 저장하지 못했어요.")
    }

    var details: [String] {
        var lines: [String] = []
        if let failure { lines.append(Self.detail(failure)) }
        if failure != nil && unexpectedExit { lines.append(L10n.render("이전 실행이 정상적으로 종료되지 않았어요.")) }
        if relaunchStopped { lines.append(L10n.render("반복 종료로 자동 재시작을 멈췄어요.")) }
        if storageFailed {
            lines.append(
                unexpectedExit || failure != nil
                    ? L10n.render("시작 상태를 저장하지 못했어요.")
                    : L10n.render("다음 실행에서 비정상 종료를 알리지 못할 수 있어요."))
        }
        return lines
    }

    var canAcknowledge: Bool { unexpectedExit || failure != nil }

    static func eventKey(_ state: AppLifecycleJournal.State) -> String {
        [
            state.runID?.uuidString ?? "-", state.unexpectedExit ? "exit" : "",
            state.startupFailure.map { "\($0)" } ?? "",
        ]
        .joined(separator: "|")
    }
    static let acknowledgedKey = "ui.startupNotice.acknowledgedEvent"

    static func detail(_ failure: AppLifecycleJournal.StartupFailure) -> String {
        switch failure {
        case .instanceLock: L10n.render("실행 중인 \(ProductName.app)을 확인하지 못해 시작하지 않았어요.")
        case .parentNotFound: L10n.render("로그인 항목이 \(ProductName.app) 앱을 찾지 못했어요.")
        case .parentOpen: L10n.render("로그인 항목으로 앱을 열지 못했어요.")
        case .persistence: L10n.render("시작 기록을 저장하지 못했어요.")
        }
    }
}

struct StartupNoticeBanner: View {
    @ObservedObject var startup: StartupController
    @State private var storageNoticeClosed = false
    @AppStorage(StartupNotice.acknowledgedKey) private var acknowledgedEvent = ""

    var body: some View { styledBody.buttonStyle(RelayActionButtonStyle()) }

    @ViewBuilder private var styledBody: some View {
        if let notice = StartupNotice.current(state: startup.state, storageFailed: startup.storageFailed),
            notice.canAcknowledge ? acknowledgedEvent != StartupNotice.eventKey(startup.state) : !storageNoticeClosed
        {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                    message(notice)
                    Spacer(minLength: RelayMetrics.Spacing.m)
                    actions(notice)
                }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    message(notice)
                    actions(notice)
                }
            }
            .padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.l)
            .background(.regularMaterial)
        }
    }

    private func message(_ notice: StartupNotice) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(notice.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                ForEach(notice.details, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func actions(_ notice: StartupNotice) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            if notice.relaunchStopped {
                Button(L10n.render("설정 열기")) { SettingsNavigator.open(.general) }
            }
            if notice.canAcknowledge {
                Button(L10n.render("확인")) {
                    acknowledgedEvent = StartupNotice.eventKey(startup.state)
                    startup.acknowledge()
                }
            } else {
                Button(L10n.render("닫기")) { storageNoticeClosed = true }
            }
        }
        .fixedSize()
    }
}
