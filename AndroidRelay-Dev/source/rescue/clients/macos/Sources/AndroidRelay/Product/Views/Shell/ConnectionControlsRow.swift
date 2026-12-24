import AndroidRelayCore
import SwiftUI

struct ConnectionControlsRow: View {
    let root: ProductRoot
    @ObservedObject private var service: ProductService
    @ObservedObject private var hold: PhoneHoldLift
    var showsState = true
    var afterAction: () -> Void = {}

    init(root: ProductRoot, showsState: Bool = true, afterAction: @escaping () -> Void = {}) {
        self.root = root
        service = root.service
        hold = root.phoneHoldLift
        self.showsState = showsState
        self.afterAction = afterAction
    }

    var body: some View {
        let now = Date()
        let schedule = ConnectionControlsModel.timelineDates(
            showsState: showsState, phase: service.phase, pausedUntil: root.pauseDeadline, now: now)
        if !schedule.isEmpty {
            TimelineView(.explicit([now] + schedule)) { context in content(at: context.date) }
        } else {
            content(at: now)
        }
    }

    private func content(at date: Date) -> some View {
        let model = ConnectionControlsModel(phase: service.phase, pausedUntil: root.pauseDeadline, now: date)
        let line = ConnectionControlsModel.stateLine(phase: service.phase, pausedUntil: root.pauseDeadline, at: date)
        return VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            if showsState {
                Text(line).font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.render("연결 상태") + ", " + line)
            }
            HStack {
                ForEach(
                    PhoneHoldPresentation.actions(
                        model.actions(phoneHoldLift: false), held: hold.held, offered: hold.offered),
                    id: \.self
                ) { action in
                    Button(role: action == .disconnect ? .destructive : nil) {
                        perform(action)
                    } label: {
                        let title = ConnectionControlsModel.title(action)
                        if action == .disconnect {
                            Text(title).foregroundStyle(RelayStatusColor.danger)
                        } else {
                            Text(title)
                        }
                    }
                }
            }
        }
    }

    private func perform(_ action: ConnectionControlsModel.Action) {
        ConnectionControlsRunner.perform(action, service: service)
        afterAction()
    }
}

@MainActor enum ConnectionControlsRunner {
    static var liftPhoneHold: (@MainActor () async -> Void)?

    static func perform(
        _ action: ConnectionControlsModel.Action, service: ProductService,
        openSettings: () -> Void = { SettingsNavigator.open(.connection) }
    ) {
        switch action {
        case .pause: service.pause()
        case .disconnect: service.disconnect()
        case .resume, .connect:
            if service.preferences.loadState == .invalid { openSettings() } else { Task { await service.reconnect() } }
        case .liftPhoneHold: if let lift = liftPhoneHold { Task { await lift() } }
        }
    }
}
