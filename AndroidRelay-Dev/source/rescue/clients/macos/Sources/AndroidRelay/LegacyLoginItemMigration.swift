import AndroidRelayCore
import Darwin
import Foundation

struct LegacyLoginItemMigration: Sendable {
    enum Failure: Error { case unexpectedFile, launchctl, stillLoaded }
    let directory: URL
    let userID: UInt32
    let runner: any CommandRunning
    init(
        directory: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents"),
        userID: UInt32 = getuid(), runner: any CommandRunning = LiveCommandRunner(timeout: 5)
    ) {
        self.directory = directory
        self.userID = userID
        self.runner = runner
    }
    func remove() async throws {
        let file = directory.appending(path: AppLaunchContract.launchAgentLabel + ".plist")
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: file.path)
        if exists {
            let meta = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) <= 16_384,
                let data = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
                    as? [String: Any],
                data["Label"] as? String == AppLaunchContract.launchAgentLabel,
                let arguments = data["ProgramArguments"] as? [String], arguments.count == 5,
                arguments[0] == "/usr/bin/open", arguments[1] == "-gj",
                arguments[2].hasSuffix(".app"), arguments[3] == "--args",
                arguments[4] == AppLaunchContract.backgroundSyncArgument
            else { throw Failure.unexpectedFile }
        }
        let target = "gui/\(userID)/\(AppLaunchContract.launchAgentLabel)"
        if try await isLoaded(target) {
            _ = try await run(["bootout", target])
            guard try await !isLoaded(target) else { throw Failure.stillLoaded }
        }
        if exists { try manager.removeItem(at: file) }
    }
    private func isLoaded(_ target: String) async throws -> Bool {
        switch try await run(["print", target]).exitCode {
        case 0: return true
        case 3, 113: return false
        default: throw Failure.launchctl
        }
    }
    private func run(_ arguments: [String]) async throws -> CommandResult {
        try await runner.run(executableURL: URL(fileURLWithPath: "/bin/launchctl"), arguments: arguments)
    }
}
