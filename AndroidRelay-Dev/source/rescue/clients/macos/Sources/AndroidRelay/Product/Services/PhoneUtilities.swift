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
enum PermissionRepairResult: Equatable { case opened, phoneSteps(PhonePermission), changedDevice, failed }

@MainActor protocol PhoneUtilityRequestTransport: AnyObject {
    var supportsGatewayUtilities: Bool { get }
    func requestGatewayUtility(_ utility: GatewayUtility, deviceID: String) async throws -> GatewayUtilityResult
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
    private let requestFind: (String, FindMode) async throws -> ProductFindPhoneState
    private let requestDnd: (DndMode?) async throws -> ProductDndState
    private var device: String?
    private var revision: Int64?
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
        }
        if revision != status?.revision || dnd != status?.dndControl {
            dndObservation = UUID()
            revision = status?.revision
            dnd = status?.dndControl
        }
        finding = status?.findPhone
        if status?.findPhone?.state == "failed" { findFailed = true }
    }
    func find(_ mode: FindMode) async { await runFind("findPhone", mode: mode) }
    func stopFinding() async { await runFind("findPhoneStop", mode: .both) }
    private func runFind(_ action: String, mode: FindMode) async {
        guard !findBusy else { return }
        findBusy = true
        findFailed = false
        let token = generation
        defer { findBusy = false }
        do {
            let result = try await requestFind(action, mode)
            guard token == generation else { return }
            finding = result
            findFailed = result.state == "failed"
        } catch { if token == generation { findFailed = true } }
    }
    func refreshDnd() async { await setDnd(nil) }
    func setDnd(_ mode: DndMode?) async {
        guard !dndBusy else { return }
        dndBusy = true
        dndFailed = false
        let token = generation
        let startingObservation = dndObservation
        defer { dndBusy = false }
        do {
            let value = try await requestDnd(mode)
            guard token == generation, dndObservation == startingObservation else { return }
            dnd = value
        } catch { if token == generation { dndFailed = true } }
    }
}
