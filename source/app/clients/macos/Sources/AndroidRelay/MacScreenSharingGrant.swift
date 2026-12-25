import AndroidRelayCore
import ColorSync
import Combine
import CoreGraphics
import Foundation

@MainActor final class MacScreenSharingGrant: ObservableObject {
    struct Approval {
        let epoch: UUID, peer: String, display: UInt32
        let inputAllowed: Bool
        let stillPaired: @MainActor () -> Bool
        init(
            epoch: UUID, peer: String, display: UInt32, inputAllowed: Bool = false,
            stillPaired: @escaping @MainActor () -> Bool
        ) {
            self.epoch = epoch
            self.peer = peer
            self.display = display
            self.inputAllowed = inputAllowed
            self.stillPaired = stillPaired
        }
    }
    struct SavedConsent: Equatable {
        let peer: String
        let displayResource: String
        let inputAllowed: Bool
    }
    enum SavedState: Equatable {
        case unknown, none
        case saved(SavedConsent)
        case unreadable
        case revocationNotSaved(peer: String)
    }
    @Published private(set) var approval: Approval?
    @Published private(set) var saved: SavedState = .unknown
    private let persistence: MacApplicationConsentStore
    private let screenPermitted: @MainActor () -> Bool
    private let inputPermitted: @MainActor () -> Bool
    private let displayIdentity: @MainActor (UInt32) -> String?
    private var consent: MacApplicationConsent?
    private var pendingRevocations = Set<String>()
    @Published private(set) var persistenceError: (any Error)?
    init(
        consentStore: MacApplicationConsentStore = .init(),
        screenPermitted: @escaping @MainActor () -> Bool = { MacScreenCapturePermission.permitted },
        inputPermitted: @escaping @MainActor () -> Bool = { false },
        displayIdentity: @escaping @MainActor (UInt32) -> String? = { display in
            guard CGDisplayIsOnline(display) != 0,
                let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue()
            else { return nil }
            return CFUUIDCreateString(nil, uuid) as String
        }
    ) {
        persistence = consentStore
        self.screenPermitted = screenPermitted
        self.inputPermitted = inputPermitted
        self.displayIdentity = displayIdentity
    }
    var revoked: (@MainActor (UUID) -> Void)?
    func approve(
        peer: String, display: UInt32, inputAllowed: Bool = false, stillPaired: @escaping @MainActor () -> Bool
    ) {
        guard UUID(uuidString: peer) != nil, display != 0, stillPaired() else { return }
        suspend()
        activate(peer: peer, display: display, inputAllowed: inputAllowed, stillPaired: stillPaired)
    }
    func approveDurably(
        peer: String, display: UInt32, inputAllowed: Bool = false,
        stillPaired: @escaping @MainActor () -> Bool
    ) throws {
        suspend()
        guard UUID(uuidString: peer) != nil, stillPaired(), screenPermitted(),
            !inputAllowed || inputPermitted(), let resource = displayIdentity(display)
        else { throw MacApplicationConsentStore.Failure.invalidScope }
        do {
            consent = try persistence.approve(
                pairingID: peer, scope: .init(capability: .screen, resource: resource, inputAllowed: inputAllowed))
        } catch {
            refreshSaved(peer: peer)
            throw error
        }
        persistenceError = nil
        pendingRevocations.remove(peer)
        saved = .saved(.init(peer: peer, displayResource: resource, inputAllowed: inputAllowed))
        activate(peer: peer, display: display, inputAllowed: inputAllowed, stillPaired: stillPaired)
    }
    @discardableResult func restore(
        peer: String, display: UInt32, inputAllowed: Bool = false,
        stillPaired: @escaping @MainActor () -> Bool
    ) throws -> Bool {
        suspend()
        guard UUID(uuidString: peer) != nil, stillPaired(), screenPermitted(),
            let resource = displayIdentity(display)
        else { return false }
        let scope = MacApplicationConsentScope(capability: .screen, resource: resource, inputAllowed: inputAllowed)
        guard
            let record = try persistence.records(pairingID: peer, capability: .screen).first(where: {
                $0.scope == scope
            })
        else { return false }
        consent = record
        activate(peer: peer, display: display, inputAllowed: inputAllowed, stillPaired: stillPaired)
        return true
    }
    @discardableResult func restoreSaved(
        peer: String, displays: [UInt32],
        stillPaired: @escaping @MainActor () -> Bool
    ) throws -> Bool {
        do {
            let records = try persistence.records(pairingID: peer, capability: .screen)
            saved = Self.state(peer: peer, records: records)
            guard records.count == 1, let record = records.first,
                let display = displays.first(where: { displayIdentity($0) == record.scope.resource })
            else {
                suspend()
                return false
            }
            let restored = try restore(
                peer: peer, display: display, inputAllowed: record.scope.inputAllowed == true,
                stillPaired: stillPaired)
            persistenceError = nil
            return restored
        } catch {
            suspend()
            persistenceError = error
            saved = failedReadState(error: error, peer: peer)
            throw error
        }
    }
    func refreshSaved(peer: String?) {
        guard let peer else {
            if case .revocationNotSaved = saved { return }
            saved = .none
            return
        }
        do {
            saved = Self.state(peer: peer, records: try persistence.records(pairingID: peer, capability: .screen))
        } catch { saved = failedReadState(error: error, peer: peer) }
    }
    func display(for consent: SavedConsent, among displays: [UInt32]) -> UInt32? {
        displays.first { displayIdentity($0) == consent.displayResource }
    }
    private static func state(peer: String, records: [MacApplicationConsent]) -> SavedState {
        switch records.count {
        case 0: .none
        case 1:
            .saved(
                .init(
                    peer: peer, displayResource: records[0].scope.resource,
                    inputAllowed: records[0].scope.inputAllowed == true))
        default: .unreadable
        }
    }
    private func failedReadState(error: any Error, peer: String) -> SavedState {
        if pendingRevocations.contains(peer), case .fenced? = error as? MacApplicationConsentStore.Failure {
            return .revocationNotSaved(peer: peer)
        }
        return .unreadable
    }
    private func activate(
        peer: String, display: UInt32, inputAllowed: Bool, stillPaired: @escaping @MainActor () -> Bool
    ) {
        approval = .init(
            epoch: UUID(), peer: peer, display: display, inputAllowed: inputAllowed, stillPaired: stillPaired)
    }
    func permits(peer: String, epoch: UUID) -> Bool {
        guard let approval else { return false }
        guard approval.peer == peer, approval.epoch == epoch else { return false }
        guard approval.stillPaired(), screenPermitted() else {
            suspend()
            return false
        }
        if let consent {
            guard displayIdentity(approval.display) == consent.scope.resource else {
                suspend()
                return false
            }
            do {
                guard try persistence.contains(consent) else {
                    suspend()
                    return false
                }
                return true
            } catch {
                persistenceError = error
                suspend()
                return false
            }
        }
        return true
    }
    func suspend() {
        consent = nil
        guard let old = approval else { return }
        approval = nil
        revoked?(old.epoch)
    }
    func revokeConsent(peer: String) throws {
        suspend()
        do { try persistence.revoke(pairingID: peer, capability: .screen) } catch {
            pendingRevocations.insert(peer)
            saved = .revocationNotSaved(peer: peer)
            throw error
        }
        pendingRevocations.remove(peer)
        persistenceError = nil
        saved = .none
    }
    func revoke() {
        guard let peer = approval?.peer ?? consent?.pairingID else {
            suspend()
            return
        }
        do { try revokeConsent(peer: peer) } catch { persistenceError = error }
    }
}
