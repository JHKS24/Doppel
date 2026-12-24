import AndroidRelayCore
import Combine
import SwiftUI

struct MenuBarStatus: Equatable {
    enum Badge: Equatable { case none, paused, mirroring }

    let symbol: String
    let badge: Badge
    let phase: ConnectionPhase
    let connected: Bool
    let gap: PhoneGap?
    let phoneHeld: Bool

    init(phase: ConnectionPhase, connected: Bool, mirroring: Bool, gap: PhoneGap? = nil, phoneHeld: Bool = false) {
        self.gap = gap
        self.phoneHeld = phoneHeld
        self.phase = phase
        self.connected = connected
        if phase == .paused {
            symbol = "iphone.gen3"
            badge = .paused
        } else if !connected {
            symbol = "iphone.gen3.slash"
            badge = .none
        } else {
            symbol = "iphone.gen3.radiowaves.left.and.right"
            badge = mirroring ? .mirroring : .none
        }
    }

    var accessibilityLabel: String {
        let state = badge == .mirroring ? L10n.render("폰 화면 표시 중") : connectionTitle
        return L10n.render("\(ProductName.app), \(state)")
    }

    var connectionTitle: String {
        if connected { return phase.title }
        if phoneHeld { return V4DeviceCard.detail(.phoneStopped(.held)) }
        return gap?.line ?? (phase == .connected ? L10n.render("연결 끊김") : phase.title)
    }
}

public struct RelayMenuBarLabel: View {
    @StateObject private var model: MenuBarStatusObservation

    public init(root: ProductRoot) {
        _model = StateObject(wrappedValue: MenuBarStatusObservation(root: root))
    }

    public var body: some View {
        let status = model.status
        Image(nsImage: DoppelMenuBarIcon.image)
            .opacity(status.connected || status.phase == .paused ? 1 : 0.55)
            .overlay(alignment: status.badge == .paused ? .center : .bottomTrailing) {
                if status.badge != .none {
                    Circle().frame(width: RelayMetrics.Size.menuStatusBadge, height: RelayMetrics.Size.menuStatusBadge)
                        .offset(
                            x: status.badge == .mirroring ? RelayMetrics.Spacing.xxs : .zero,
                            y: .zero)
                }
            }
            .accessibilityLabel(status.accessibilityLabel)
    }
}

@MainActor final class MenuBarStatusObservation: ObservableObject {
    @Published private(set) var status: MenuBarStatus
    private var observation: AnyCancellable?

    init(initial: MenuBarStatus, updates: AnyPublisher<MenuBarStatus, Never>) {
        status = initial
        observation = updates.removeDuplicates().sink { [weak self] next in
            guard self?.status != next else { return }
            self?.status = next
        }
    }

    convenience init(root: ProductRoot) {
        let service = root.service
        let mirror = root.mirror
        let connected = Self.connectionUpdates(
            phase: service.$phase.eraseToAnyPublisher(),
            deviceID: service.$status.map { $0?.deviceID }.eraseToAnyPublisher(),
            identity: service.$identityEpoch.eraseToAnyPublisher(),
            permission: root.preferences.$policy.map {
                Permission(enabled: $0.connectionEnabled, pauseUntil: $0.pauseUntilEpochSeconds)
            }.eraseToAnyPublisher(),
            selectedDeviceID: { [weak service] in service?.mainDeviceID })
        let mirroring = mirror.$state.map(\.hasScreen).removeDuplicates()
        let updates = connected.combineLatest(
            mirroring, service.$gap.removeDuplicates(), root.phoneHoldLift.$held.removeDuplicates()
        )
        .map { connection, mirroring, gap, held in
            MenuBarStatus(
                phase: connection.phase, connected: connection.connected, mirroring: mirroring, gap: gap,
                phoneHeld: held)
        }.eraseToAnyPublisher()
        self.init(
            initial: MenuBarStatus(
                phase: service.phase, connected: service.isConnected,
                mirroring: mirror.state.hasScreen, gap: service.gap, phoneHeld: root.phoneHoldLift.held),
            updates: updates)
    }

    struct Connection: Equatable {
        let phase: ConnectionPhase
        let connected: Bool
    }

    struct Permission: Equatable {
        let enabled: Bool
        let pauseUntil: TimeInterval

        func allows(at now: TimeInterval) -> Bool { enabled && now >= pauseUntil }
    }

    static func connectionUpdates(
        phase: AnyPublisher<ConnectionPhase, Never>,
        deviceID: AnyPublisher<String?, Never>, identity: AnyPublisher<Int, Never>,
        permission: AnyPublisher<Permission, Never>, selectedDeviceID: @escaping () -> String?,
        now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) -> AnyPublisher<Connection, Never> {
        Publishers.CombineLatest4(
            phase.removeDuplicates(), deviceID.removeDuplicates(),
            identity.removeDuplicates(), permission.removeDuplicates()
        )
        .map { phase, deviceID, _, permission in
            Connection(
                phase: phase,
                connected: permission.allows(at: now()) && phase == .connected
                    && deviceID != nil && deviceID == selectedDeviceID())
        }.removeDuplicates().eraseToAnyPublisher()
    }
}
