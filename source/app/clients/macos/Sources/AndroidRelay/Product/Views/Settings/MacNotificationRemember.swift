import AndroidRelayCore
import Foundation

protocol MacNotificationConsentEditing: Sendable {
    func readConsent(for principal: String) async throws -> MacNotificationGrantStore.Consent?
    func setGrant(_ principal: String, preview: Bool, scope: MacNotificationGrantStore.Scope) async throws
    func removeSaved(pairingID: String) async throws
}
extension MacNotificationController: MacNotificationConsentEditing {
    func readConsent(for principal: String) async throws -> MacNotificationGrantStore.Consent? {
        try await consent(for: principal)
    }
    func removeSaved(pairingID: String) async throws { try revoke(pairingID: pairingID) }
}
extension MacNotificationGrantStore: MacNotificationConsentEditing {
    func readConsent(for principal: String) async throws -> Consent? { try consent(for: principal) }
    func removeSaved(pairingID: String) throws { try revoke(pairingID: pairingID) }
}

enum MacNotificationRemember {
    enum State: Equatable {
        case notApproved
        case connection(preview: Bool)
        case saved(preview: Bool)
        case unavailable
        case checking

        var remembered: Bool { if case .saved = self { true } else { false } }
        var preview: Bool? {
            switch self {
            case .connection(let value), .saved(let value): value
            case .notApproved, .unavailable, .checking: nil
            }
        }
    }
    enum Outcome: Equatable { case saved, connectionOnly, removed, unchanged, failed(removingSaved: Bool) }

    static func read(_ editor: any MacNotificationConsentEditing, pairingID: String?) async -> State {
        guard let pairingID else { return .notApproved }
        do {
            switch try await editor.readConsent(for: pairingID) {
            case nil: return .notApproved
            case let consent? where consent.scope == .pairing: return .saved(preview: consent.preview)
            case let consent?: return .connection(preview: consent.preview)
            }
        } catch { return MacNotificationController.isPending(error) ? .checking : .unavailable }
    }

    static func settledRead(
        _ editor: any MacNotificationConsentEditing, pairingID: String?, attempts: Int = 20,
        pause: @Sendable () async -> Void = { try? await Task.sleep(for: .milliseconds(250)) }
    ) async -> State {
        var state = await read(editor, pairingID: pairingID)
        var left = attempts
        while state == .checking, left > 0, !Task.isCancelled {
            left -= 1
            await pause()
            state = await read(editor, pairingID: pairingID)
        }
        return state == .checking ? .unavailable : state
    }

    static func set(
        _ remember: Bool, pairingID: String, preview: Bool, current: State,
        editor: any MacNotificationConsentEditing
    ) async -> Outcome {
        if remember {
            do {
                try await editor.setGrant(pairingID, preview: preview, scope: .pairing)
                return .saved
            } catch { return .failed(removingSaved: false) }
        }
        if current == .unavailable {
            do {
                try await editor.removeSaved(pairingID: pairingID)
                return .removed
            } catch { return .failed(removingSaved: true) }
        }
        guard current.remembered else { return .unchanged }
        do {
            try await editor.setGrant(pairingID, preview: preview, scope: .connection)
            return .connectionOnly
        } catch MacControlErrorCode.permissionDenied {
            do {
                try await editor.removeSaved(pairingID: pairingID)
                return .removed
            } catch { return .failed(removingSaved: true) }
        } catch { return .failed(removingSaved: true) }
    }

    static func approvalScope(_ current: State) -> MacNotificationGrantStore.Scope {
        current.remembered ? .pairing : .connection
    }

    static let title = "이 기기의 Mac 알림 허용 기억"
    static let explanation = "켜 두면 다시 연결하거나 앱을 다시 열어도 이 기기의 Mac 알림 보기 허용이 유지돼요. Mac 알림 권한을 끄거나 기기 연결을 해제하면 지워져요."

    static func message(_ outcome: Outcome) -> String? {
        switch outcome {
        case .saved: L10n.render("이 기기의 허용을 기억해요")
        case .connectionOnly: L10n.render("저장된 허용을 지웠어요. 현재 연결에서만 허용돼요")
        case .removed: L10n.render("저장된 허용을 지웠어요")
        case .unchanged: nil
        case .failed(removingSaved: false): L10n.render("허용을 저장하지 못했고 지금 연결의 Mac 알림 보기도 멈췄어요. 다시 시도해 주세요")
        case .failed(removingSaved: true): L10n.render("지금 연결의 Mac 알림 보기는 멈췄지만 저장된 허용을 지우지 못했어요. 다시 시도해 주세요")
        }
    }
    static let unavailableLine = "저장된 허용 상태를 확인하지 못했어요. 다시 시도해 주세요"
    static let checkingLine = "저장된 허용 상태를 확인하는 중이에요"

    enum RevokeOutcome: Equatable { case revoked, failed }
    static func revoke(_ revoke: @Sendable () async throws -> Void) async -> RevokeOutcome {
        do {
            try await revoke()
            return .revoked
        } catch { return .failed }
    }
    static func message(_ outcome: RevokeOutcome) -> String {
        switch outcome {
        case .revoked: L10n.render("Mac 알림 권한을 껐어요")
        case .failed: L10n.render("Mac 알림 권한을 끄지 못했어요. 다시 시도해 주세요")
        }
    }
}
