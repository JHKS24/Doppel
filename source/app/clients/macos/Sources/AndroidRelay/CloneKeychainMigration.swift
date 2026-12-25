import AndroidRelayCore
import Combine
import Foundation
import Security

enum CloneKeychainMigration {
    enum Scope: String, Sendable, CaseIterable {
        case pairings, applicationConsent, clipboardHistory
        var accounts: [String] {
            switch self {
            case .pairings: ["paired-devices-v1", "primary-device"]
            case .applicationConsent: ["authenticated-phone-application-consent-v1"]
            case .clipboardHistory: ["clipboard-history-aes256-v1"]
            }
        }
    }
    enum Failure: Error, Equatable { case approvalRequired, verificationFailed }

    static func migrate(
        scope: Scope, read: (String, Bool) throws -> Data?,
        saveExisting: (String, Data) throws -> Void,
        pairedAccounts: (Data) throws -> [String] = { _ in [] }
    ) throws {
        var accounts = scope.accounts
        var index = 0
        while index < accounts.count {
            let account = accounts[index]
            index += 1
            let data: Data?
            do { data = try read(account, false) } catch {
                guard needsApproval(error) else { throw error }
                data = try read(account, true)
            }
            guard let data else { continue }
            try saveExisting(account, data)
            guard try read(account, false) == data else { throw Failure.verificationFailed }
            if account == "paired-devices-v1" {
                accounts += try pairedAccounts(data).filter { !accounts.contains($0) }
            }
        }
    }

    static func needsApproval(_ error: Error) -> Bool {
        guard let error = error as? RelayKeychainError else { return false }
        switch error {
        case .reauthorizationRequired: return true
        case .operationFailed(let code): return [errSecInteractionNotAllowed, errSecAuthFailed].contains(code)
        }
    }
}

@MainActor final class CloneKeychainMigrationController: ObservableObject {
    enum State: Equatable {
        case idle, running(CloneKeychainMigration.Scope), completed(CloneKeychainMigration.Scope)
        case cancelled(CloneKeychainMigration.Scope), approvalRequired(CloneKeychainMigration.Scope)
        case failed(CloneKeychainMigration.Scope, Int32?)
    }
    @Published private(set) var state: State = .idle
    private let migrate: (CloneKeychainMigration.Scope) async throws -> Void
    private let refreshed: (CloneKeychainMigration.Scope) async throws -> Void
    init(
        migrate: @escaping (CloneKeychainMigration.Scope) async throws -> Void = {
            try await ClonePairingAuthorizationCommand.authorizeFromUserAction(scope: $0)
        }, refreshed: @escaping (CloneKeychainMigration.Scope) async throws -> Void
    ) {
        self.migrate = migrate
        self.refreshed = refreshed
    }
    func recoverFromUserAction(_ scope: CloneKeychainMigration.Scope) async {
        if case .running = state { return }
        state = .running(scope)
        do {
            try await migrate(scope)
            try await refreshed(scope)
            state = .completed(scope)
        } catch RelayKeychainError.operationFailed(errSecUserCanceled) {
            state = .cancelled(scope)
        } catch CloneKeychainMigration.Failure.approvalRequired {
            state = .approvalRequired(scope)
        } catch {
            if CloneKeychainMigration.needsApproval(error) {
                state = .approvalRequired(scope)
            } else if case .operationFailed(let code)? = error as? RelayKeychainError {
                state = .failed(scope, code)
            } else {
                state = .failed(scope, nil)
            }
        }
    }
}
