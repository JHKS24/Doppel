import Foundation

public struct Tailscale: Sendable {
    public enum Status: Equatable, Sendable {
        case notInstalled, needsLogin, stopped, needsApproval, starting, otherUser, unknown
        case running(dnsName: String, https: Bool, serving: Bool)

        public var relayURL: String? {
            guard case .running(let dnsName, true, true) = self else { return nil }
            return "wss://\(dnsName):8443"
        }
    }

    public enum Failure: Error, Equatable { case notInstalled, commandFailed }
    public static var executable: URL? {
        [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/usr/local/bin/tailscale",
            "/opt/homebrew/bin/tailscale",
        ]
        .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
    private let executable: @Sendable () -> URL?
    private let runner: any CommandRunning
    public var isInstalled: Bool { executable() != nil }

    public init(
        executable: @autoclosure @escaping @Sendable () -> URL? = Self.executable,
        runner: any CommandRunning = LiveCommandRunner(
            timeout: 30, outputLimit: 1_048_576,
            environment: ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { _, value in value })
    ) {
        self.executable = executable
        self.runner = runner
    }

    public func status() async throws -> Status {
        guard let executable = executable() else { return .notInstalled }
        let status = try await runner.run(executableURL: executable, arguments: ["status", "--json"])
        guard status.exitCode == 0 else { throw Failure.commandFailed }
        struct Node: Decodable { let DNSName: String? }
        struct State: Decodable {
            let BackendState: String
            let `Self`: Node?
            let CertDomains: [String]?
        }
        let state = try JSONDecoder().decode(State.self, from: status.standardOutputBytes)
        switch state.BackendState {
        case "Stopped": return .stopped
        case "NeedsLogin": return .needsLogin
        case "NeedsMachineAuth": return .needsApproval
        case "Starting": return .starting
        case "InUseOtherUser": return .otherUser
        case "Running": break
        default: return .unknown
        }
        guard let name = state.Self?.DNSName, !name.isEmpty else { return .unknown }
        let dnsName = name.hasSuffix(".") ? String(name.dropLast()) : name
        let serve = try await runner.run(executableURL: executable, arguments: ["serve", "status", "--json"])
        guard serve.exitCode == 0 else { throw Failure.commandFailed }
        struct Handler: Decodable { let Proxy: String? }
        struct Web: Decodable { let Handlers: [String: Handler]? }
        struct Serve: Decodable { let Web: [String: Web]? }
        let configuration = try JSONDecoder().decode(Serve.self, from: serve.standardOutputBytes)
        let serving =
            configuration.Web?.contains { key, value in
                key == "\(dnsName):8443" && value.Handlers?["/"]?.Proxy == "http://127.0.0.1:8788"
            } == true
        return .running(dnsName: dnsName, https: state.CertDomains?.contains(dnsName) == true, serving: serving)
    }

    public func stopServing() async {
        if case .running(_, _, serving: true)? = try? await status() { try? await setServe(on: false) }
    }
    public func setServe(on: Bool) async throws {
        guard let executable = executable() else { throw Failure.notInstalled }
        let arguments =
            on
            ? ["serve", "--bg", "--https=8443", "http://127.0.0.1:8788"]
            : ["serve", "--https=8443", "off"]
        guard try await runner.run(executableURL: executable, arguments: arguments).exitCode == 0 else {
            throw Failure.commandFailed
        }
    }
}
