import AndroidRelayCore
import SwiftUI

enum PhoneConnectAction: Equatable {
    case connect, reconnect, reconnecting

    static func resolve(paired: Bool, phase: ConnectionPhase) -> Self {
        guard paired else { return .connect }
        switch phase {
        case .searching, .connecting, .reconnecting: return .reconnecting
        case .connected, .disconnected, .paused: return .reconnect
        }
    }

    var title: String {
        switch self {
        case .connect: L10n.render("폰 연결하기")
        case .reconnect: L10n.render("다시 연결")
        case .reconnecting: L10n.render("지금 다시 연결")
        }
    }

    @MainActor func perform(navigation: ShellNavigation = .shared, reconnect: () -> Void) {
        switch self {
        case .connect: navigation.connectPhone()
        case .reconnect, .reconnecting: reconnect()
        }
    }
}

extension PairedDeviceStore {
    var hasSavedDevice: Bool { value.devices.contains { $0.cleanupPending != true } }
}

struct PhoneConnectButton: View {
    @ObservedObject var service: ProductService
    @ObservedObject var pairings: PairedDeviceStore
    var body: some View {
        let action = PhoneConnectAction.resolve(paired: pairings.hasSavedDevice, phase: service.phase)
        Button {
            action.perform { Task { await service.reconnect() } }
        } label: {
            if action == .reconnecting {
                HStack(spacing: RelayMetrics.Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text(action.title)
                }
            } else {
                Text(action.title)
            }
        }
    }
}
