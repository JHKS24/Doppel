import AndroidRelayCore
import SwiftUI

enum PhoneConnectAction: Equatable {
    case connect, reconnect, reconnecting, lift, held

    static func resolve(
        paired: Bool, phase: ConnectionPhase, held: Bool = false, off: Bool = false, offered: Bool = false,
        cable: Bool = false
    ) -> Self {
        guard paired else { return .connect }
        if off, cable { return .reconnect }
        guard !off, let hold = PhoneHoldPresentation.reconnect(held: held, offered: offered, phase: phase) else {
            return .held
        }
        if hold == .lift { return .lift }
        switch phase {
        case .searching, .connecting, .reconnecting: return .reconnecting
        case .connected, .disconnected, .paused: return .reconnect
        }
    }

    @MainActor static func current(_ service: ProductService, paired: Bool) -> Self {
        let held = service.phoneHeld
        let paused = service.preferences.policy.pauseUntilEpochSeconds > Date().timeIntervalSince1970
        return resolve(
            paired: paired, phase: paused ? .paused : service.phase, held: held, off: service.phoneOff,
            offered: PhoneHoldPresentation.liftOffered(
                held: held, allowsMacLift: PhoneHoldLift.allowsMacLift(service),
                liftAvailable: service.phoneHoldLiftAvailable), cable: service.phoneOnCable)
    }

    var isEnabled: Bool { self != .held }
    var help: String { isEnabled ? "" : PhoneHoldPresentation.hint }

    var title: String {
        switch self {
        case .connect: L10n.render("폰 연결하기")
        case .reconnect, .held: L10n.render("다시 연결")
        case .lift: PhoneHoldPresentation.title(.lift)
        case .reconnecting: L10n.render("지금 다시 연결")
        }
    }

    @MainActor func perform(navigation: ShellNavigation = .shared, reconnect: () -> Void) {
        switch self {
        case .connect: navigation.connectPhone()
        case .reconnect, .reconnecting, .lift: reconnect()
        case .held: break
        }
    }
    @MainActor func perform(service: ProductService) {
        perform { ConnectionControlsRunner.perform(self == .lift ? .liftPhoneHold : .connect, service: service) }
    }
}

extension PairedDeviceStore {
    var hasSavedDevice: Bool { value.devices.contains { $0.cleanupPending != true } }
}

struct PhoneConnectButton: View {
    @ObservedObject var service: ProductService
    @ObservedObject var pairings: PairedDeviceStore
    var body: some View {
        let action = PhoneConnectAction.current(service, paired: pairings.hasSavedDevice)
        Button {
            action.perform(service: service)
        } label: {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                if action == .reconnecting, service.gap == nil { ProgressView().controlSize(.small) }
                Text(action.title)
            }
        }
        .buttonStyle(RelayActionButtonStyle(prominent: action != .reconnecting))
        .disabled(!action.isEnabled).help(action.help)
        .preference(key: ShellPageProblem.self, value: .connection)
    }
}
