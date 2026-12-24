import AndroidRelayCore
import Combine
import Foundation

enum PhoneHoldPresentation {
    static func liftOffered(held: Bool, allowsMacLift: Bool?, liftAvailable: Bool) -> Bool {
        held && allowsMacLift == true && liftAvailable
    }

    enum Reconnect: Equatable { case connect, reconnect, lift }
    static func reconnect(held: Bool, offered: Bool, phase: ConnectionPhase) -> Reconnect? {
        if held { return offered ? .lift : nil }
        return phase == .disconnected ? .connect : .reconnect
    }
    static var hint: String { L10n.render("폰의 \(ProductName.app)에서 다시 연결해 주세요") }
    static func title(_ value: Reconnect) -> String {
        switch value {
        case .connect: L10n.render("연결하기")
        case .reconnect: L10n.render("다시 연결")
        case .lift: ConnectionControlsModel.title(.liftPhoneHold)
        }
    }

    static func actions(_ base: [ConnectionControlsModel.Action], held: Bool, offered: Bool) -> [ConnectionControlsModel
        .Action]
    {
        var result = base.filter { $0 != .liftPhoneHold }
        if held { result.removeAll { $0 == .resume || $0 == .connect } }
        if held && offered { result.append(.liftPhoneHold) }
        return result
    }
}

@MainActor final class PhoneHoldLift: ObservableObject {
    @Published private(set) var held = false
    @Published private(set) var offered = false

    private let isHeld: () -> Bool
    private let allowsMacLift: () -> Bool?
    private let liftAvailable: () -> Bool
    private let liftAction: () async -> Void
    private var subscriptions = Set<AnyCancellable>()
    private var cancelHoldObservation: (@Sendable () -> Void)?
    private let syncsSharedFlag: Bool

    init(
        isHeld: @escaping () -> Bool, allowsMacLift: @escaping () -> Bool?, liftAvailable: @escaping () -> Bool,
        lift: @escaping () async -> Void, syncsSharedFlag: Bool = false
    ) {
        self.isHeld = isHeld
        self.allowsMacLift = allowsMacLift
        self.liftAvailable = liftAvailable
        liftAction = lift
        self.syncsSharedFlag = syncsSharedFlag
        refresh()
    }

    static func allowsMacLift(_ service: ProductService?) -> Bool? { service?.authenticatedAllowMacResume }

    convenience init(
        service: ProductService, connection: ConnectionController, registry: RelaySessionRegistry = .shared
    ) {
        self.init(
            isHeld: { [weak service] in service?.mainDeviceID.map { registry.isPhoneHeld(deviceID: $0) } ?? false },
            allowsMacLift: { [weak service] in PhoneHoldLift.allowsMacLift(service) },
            liftAvailable: { [weak service] in service?.phoneHoldLiftAvailable ?? false },
            lift: { [weak service] in await service?.liftPhoneHold() }, syncsSharedFlag: true)
        cancelHoldObservation = registry.observePhoneHold { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        service.uiPublication.changes.merge(with: connection.objectWillChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &subscriptions)
    }

    deinit { cancelHoldObservation?() }

    func refresh() {
        let nowHeld = isHeld()
        let nowOffered = PhoneHoldPresentation.liftOffered(
            held: nowHeld, allowsMacLift: allowsMacLift(), liftAvailable: liftAvailable())
        if held != nowHeld { held = nowHeld }
        if offered != nowOffered { offered = nowOffered }
        if syncsSharedFlag { ConnectionControlsModel.phoneHoldLiftAvailable = nowOffered }
    }

    func lift() async {
        refresh()
        guard offered else { return }
        await liftAction()
        refresh()
    }
}
