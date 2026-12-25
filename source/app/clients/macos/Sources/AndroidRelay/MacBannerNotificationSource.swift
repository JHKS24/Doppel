import AndroidRelayCore
import Combine
import Foundation

struct MacBannerObservation: Equatable, Sendable {
    let id: String, title: String, body: String
    let observedAt: Int64
    let canClose: Bool
    var local: MacLocalNotification {
        .init(id: id, title: title, body: body, createdAt: observedAt, kind: .visibleBanner, canDismiss: canClose)
    }
}
struct MacBannerSnapshot: Sendable {
    let observations: [MacBannerObservation]
    let visibleIDs: Set<String>
}
@MainActor protocol MacBannerAccess: Sendable {
    func trusted() -> Bool
    func supported() -> Bool
    func snapshot() throws -> MacBannerSnapshot
    func close(_ expected: MacBannerObservation, authorized: @escaping @Sendable () -> Bool) throws
    func clear()
}

@MainActor final class MacBannerNotificationSource: ObservableObject, MacNotificationSourceReading {
    enum State: Equatable { case off, permissionRequired, unsupported, ready }
    @Published private(set) var isEnabled = false
    @Published private(set) var state: State = .off
    var isSupported: Bool { access.supported() }
    private let access: any MacBannerAccess
    private var epoch = UUID()
    private var visibleIDs: Set<String> = []
    private var exported: [String: MacBannerObservation] = [:]
    nonisolated init(access: any MacBannerAccess = SystemMacBannerAccess()) { self.access = access }
    func setEnabled(_ value: Bool) {
        epoch = UUID()
        exported.removeAll()
        visibleIDs.removeAll()
        access.clear()
        guard value else {
            isEnabled = false
            state = .off
            return
        }
        guard isSupported else {
            isEnabled = false
            state = .unsupported
            return
        }
        guard access.trusted() else {
            isEnabled = false
            state = .permissionRequired
            return
        }
        isEnabled = true
        state = .ready
    }
    func read() async throws -> [MacLocalNotification] {
        guard isEnabled else { return [] }
        guard isSupported else {
            setEnabled(false)
            state = .unsupported
            return []
        }
        guard access.trusted() else {
            setEnabled(false)
            state = .permissionRequired
            return []
        }
        let captured = epoch
        let snapshot = try access.snapshot()
        let values = snapshot.observations
        guard isEnabled, epoch == captured, access.trusted() else {
            exported.removeAll()
            throw MacControlErrorCode.stale
        }
        guard values.count <= 128, snapshot.visibleIDs.count <= 128,
            snapshot.visibleIDs.allSatisfy({ UUID(uuidString: $0) != nil }),
            Set(values.map(\.id)).isSubset(of: snapshot.visibleIDs), Set(values.map(\.id)).count == values.count,
            values.allSatisfy({
                UUID(uuidString: $0.id) != nil && !$0.title.isEmpty && $0.title.utf8.count <= 8192
                    && $0.body.utf8.count <= 8192 && $0.observedAt >= 0
            })
        else {
            exported.removeAll()
            throw MacControlErrorCode.unsupported
        }
        visibleIDs = snapshot.visibleIDs
        exported = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
        return values.map(\.local)
    }
    func dismiss(_ expected: MacLocalNotification, authorized: @escaping @Sendable () -> Bool) async throws {
        guard isEnabled, access.trusted() else { throw MacControlErrorCode.permissionDenied }
        let captured = epoch
        guard expected.kind == .visibleBanner, let admitted = exported[expected.id], admitted.local == expected else {
            throw MacControlErrorCode.stale
        }
        guard admitted.canClose else { throw MacControlErrorCode.unsupported }
        guard authorized() else { throw MacControlErrorCode.stale }
        let before = try await read()
        guard isEnabled, epoch == captured, before.contains(expected), authorized() else {
            throw MacControlErrorCode.stale
        }
        try access.close(admitted, authorized: authorized)
        try await confirmRemoval {
            _ = try await read()
            guard isEnabled, epoch == captured, authorized() else { throw MacControlErrorCode.stale }
            return visibleIDs.contains(expected.id)
        }
    }
}

@MainActor final class CombinedMacNotificationSource: MacNotificationSourceReading {
    private let own: any MacNotificationSourceReading
    private let banners: MacBannerNotificationSource
    nonisolated init(own: any MacNotificationSourceReading, banners: MacBannerNotificationSource) {
        self.own = own
        self.banners = banners
    }
    func read() async throws -> [MacLocalNotification] {
        var values: [MacLocalNotification]
        do { values = try await own.read() } catch MacControlErrorCode.permissionDenied where banners.isEnabled {
            values = []
        } catch MacControlErrorCode.unsupported where banners.isEnabled { values = [] }
        values += try await banners.read()
        return Array(
            values.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }.prefix(128))
    }
    func dismiss(_ expected: MacLocalNotification, authorized: @escaping @Sendable () -> Bool) async throws {
        switch expected.kind {
        case .ownStatus: try await own.dismiss(expected, authorized: authorized)
        case .visibleBanner: try await banners.dismiss(expected, authorized: authorized)
        }
    }
}
