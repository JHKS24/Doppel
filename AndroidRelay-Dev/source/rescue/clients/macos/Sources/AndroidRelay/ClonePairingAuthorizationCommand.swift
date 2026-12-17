import AndroidRelayCore
import Foundation
import Security

public enum ClonePairingAuthorizationCommand {
    static let argument = "--authorize-clone-pairing"

    static func authorizeFromUserAction(
        executable: URL? = Bundle.main.executableURL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        scope: CloneKeychainMigration.Scope = .pairings,
        launch: @Sendable (URL, [String], [String: String]) async throws -> Int32 = launchApproval
    ) async throws {
        guard let executable else { throw RelayKeychainError.operationFailed(errSecParam) }
        let arguments = scope == .pairings ? [argument] : [argument, scope.rawValue]
        let status = try await launch(executable, arguments, environment)
        switch status {
        case 0: return
        case 2: throw RelayKeychainError.operationFailed(errSecParam)
        case 3: throw RelayKeychainError.operationFailed(errSecUserCanceled)
        case 4: throw CloneKeychainMigration.Failure.approvalRequired
        case 5: throw CloneKeychainMigration.Failure.verificationFailed
        default: throw RelayKeychainError.operationFailed(errSecInternalError)
        }
    }

    private static func launchApproval(_ executable: URL, _ arguments: [String], _ environment: [String: String])
        async throws -> Int32
    {
        try await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = environment
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }.value
    }

    public static func runIfRequested(_ arguments: [String]) -> Int32? {
        let scope = arguments.count == 3 ? CloneKeychainMigration.Scope(rawValue: arguments[2]) : .pairings
        guard let scope else { return arguments.contains(argument) ? 2 : nil }
        return execute(
            arguments, identity: .current,
            setInteraction: { SystemKeychain.setUserInteractionAllowed($0) },
            authorize: { try RelayConfigurationKeychain().migrateAccessFromUserAction(scope: scope) })
    }

    static func execute(
        _ arguments: [String], identity: RelayIdentity,
        setInteraction: (Bool) -> OSStatus, authorize: () throws -> Void
    ) -> Int32? {
        guard arguments.contains(argument) else { return nil }
        let suffix = Array(arguments.dropFirst())
        guard identity.isClone,
            suffix == [argument]
                || (suffix.count == 2 && suffix[0] == argument
                    && CloneKeychainMigration.Scope(rawValue: suffix[1]) != nil)
        else { return 2 }
        guard setInteraction(false) == errSecSuccess else { return 1 }
        defer { _ = setInteraction(false) }
        do {
            try authorize()
            return 0
        } catch RelayKeychainError.operationFailed(errSecUserCanceled) { return 3 } catch CloneKeychainMigration.Failure
            .approvalRequired
        { return 4 } catch CloneKeychainMigration.Failure.verificationFailed { return 5 } catch
            where CloneKeychainMigration.needsApproval(error)
        { return 4 } catch { return 1 }
    }
}
