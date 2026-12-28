import AndroidRelayCore
import Foundation

enum PhonePermission: String, CaseIterable, Sendable {
    case calls, contacts, messages, notifications, doNotDisturb, bluetooth
    var requestCategory: PermissionRequestCategory {
        switch self {
        case .calls: .phoneCalls
        case .contacts: .phoneContacts
        case .messages: .phoneMessages
        case .notifications: .phoneNotifications
        case .doNotDisturb: .phoneDoNotDisturb
        case .bluetooth: .phoneBluetooth
        }
    }
}
enum PermissionRepairResult: Equatable {
    case opened, phoneSteps(PhonePermission), requested(PhonePermission, noticed: Bool), changedDevice, failed
}

@MainActor protocol PhoneUtilityRequestTransport: AnyObject {
    var supportsGatewayUtilities: Bool { get }
    func requestGatewayUtility(_ utility: GatewayUtility, deviceID: String) async throws -> GatewayUtilityResult
}

@MainActor func onSamePhone(_ phone: @escaping () -> String?, _ action: @escaping @MainActor () async -> Void) {
    let pressed = phone()
    Task { @MainActor in
        if let pressed, let now = phone(), now != pressed { return }
        await action()
    }
}

@MainActor final class PhoneUtilities: ObservableObject {
    enum FindMode: String, Sendable { case sound, vibration = "vibrate", both }
    enum DndMode: String, CaseIterable, Sendable { case off, priority, alarms, none }
    @Published private(set) var finding: ProductFindPhoneState?
    @Published private(set) var findBusy = false
    @Published private(set) var findFailed = false
    @Published private(set) var dnd: ProductDndState?
    @Published private(set) var dndBusy = false
    @Published private(set) var dndFailed = false
    @Published private(set) var dndHeldByPhone = false
    private var askedDndOff = false
    private var dndSeenWhileBusy: ProductDndState?
    private let requestFind: (String, FindMode) async throws -> ProductFindPhoneState
    private let requestDnd: (DndMode?) async throws -> ProductDndState
    private var device: String?
    private var revision: Int64?
    private var findObservation = UUID()
    private var dndObservation = UUID()
    private var generation = UUID()
    init(
        find: @escaping (String, FindMode) async throws -> ProductFindPhoneState,
        dnd: @escaping (DndMode?) async throws -> ProductDndState
    ) {
        requestFind = find
        requestDnd = dnd
    }
    func reconcile(_ status: ProductStatus?) {
        if device != status?.deviceID {
            generation = UUID()
            device = status?.deviceID
            dnd = nil
            finding = nil
            askedDndOff = false
            dndHeldByPhone = false
            dndFailed = false
            findFailed = false
            dndBusy = false
            findBusy = false
        }
        if revision != status?.revision || dnd != status?.dndControl {
            revision = status?.revision
            if dnd != status?.dndControl {
                dndObservation = UUID()
                dnd = status?.dndControl
            }
            if dndBusy { dndSeenWhileBusy = status?.dndControl } else { settleDndOff(status?.dndControl) }
        }
        if finding != status?.findPhone {
            findObservation = UUID()
            finding = status?.findPhone
            if finding != nil { findFailed = false }
        }
        if status?.findPhone?.state == "failed", !findFailed { findFailed = true }
    }
    @discardableResult static func perform<Value>(
        for selection: Int, current: () -> Int,
        _ action: () async -> Value
    ) async -> Value? {
        guard selection == current() else { return nil }
        let result = await action()
        return selection == current() ? result : nil
    }
    func find(_ mode: FindMode) async { await runFind("findPhone", mode: mode) }
    func stopFinding() async { await runFind("findPhoneStop", mode: .both) }
    private func runFind(_ action: String, mode: FindMode) async {
        guard !findBusy else { return }
        findBusy = true
        findFailed = false
        let token = generation
        let startingObservation = findObservation
        func answers() -> Bool {
            token == generation
                && (findObservation == startingObservation || action == "findPhoneStop" && finding?.active == true)
        }
        defer { if token == generation { findBusy = false } }
        do {
            let result = try await requestFind(action, mode)
            guard answers() else { return }
            finding = result
            findFailed = result.state == "failed"
        } catch {
            if answers() { findFailed = true }
        }
    }
    private func settleDndOff(_ state: ProductDndState?) {
        guard askedDndOff, let actual = state?.actual else { return }
        askedDndOff = actual != "off"
        dndHeldByPhone = MenuBarDndMode.isHighlighted(actual)
    }
    func refreshDnd() async { await setDnd(nil) }
    func setDnd(_ mode: DndMode?) async {
        guard !dndBusy else { return }
        dndBusy = true
        dndFailed = false
        dndSeenWhileBusy = nil
        if let mode {
            askedDndOff = mode == .off
            dndHeldByPhone = false
        }
        let token = generation
        let startingObservation = dndObservation
        defer { if token == generation { dndBusy = false } }
        do {
            let value = try await requestDnd(mode)
            guard token == generation else { return }
            if dndObservation == startingObservation && dndSeenWhileBusy?.mode != value.mode { dnd = value }
            settleDndOff(value.actual == "off" ? value : dndSeenWhileBusy)
        } catch {
            guard token == generation else { return }
            if dndObservation == startingObservation {
                dndFailed = true
                askedDndOff = false
                dndHeldByPhone = false
            } else {
                settleDndOff(dndSeenWhileBusy)
            }
        }
    }
}
